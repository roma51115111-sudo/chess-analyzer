"""Слой данных за интерфейсом Store. MemoryStore (тесты) и MySQLStore (store_mysql.py) ведут себя одинаково:
это проверяют одни и те же контрактные тесты."""
from __future__ import annotations

import hmac
import threading
import uuid
from abc import ABC, abstractmethod
from dataclasses import dataclass, replace
from datetime import datetime, timedelta


class UserGone(Exception):
    """Пользователя нет (удалён после выдачи токена)."""


class QuotaExceeded(Exception):
    def __init__(self, reason: str) -> None:  # "items" | "bytes"
        super().__init__(reason)
        self.reason = reason


class ProviderAlreadyLinked(Exception):
    """У пользователя уже привязан другой аккаунт этой платформы."""


class LinkConflict(Exception):
    """Аккаунт платформы привязан другому пользователю (UNIQUE ux_provider_uid)."""


class LinkLocked(Exception):
    """Карантин после отвязки или слишком ранняя повторная отвязка."""

    def __init__(self, retry_after: int) -> None:
        super().__init__(retry_after)
        self.retry_after = retry_after


def lock_seconds_left(since: datetime, period: timedelta, now: datetime) -> int:
    """Сколько секунд ещё действует блокировка, начатая в since (0: уже не действует)."""
    return max(0, int((since + period - now).total_seconds()))


class StoreError(Exception):
    """База недоступна или вернула неожиданную ошибку (подробности только в логе, без данных)."""


@dataclass(frozen=True)
class User:
    id: str
    email: str
    email_verified_at: datetime | None
    sync_rev: int


@dataclass(frozen=True)
class RotateResult:
    status: str  # "ok" | "invalid" | "reuse"
    user_id: str | None = None
    family_id: str | None = None


@dataclass(frozen=True)
class ItemIn:
    key: str
    payload: str  # канонический JSON-текст
    client_updated_at: datetime | None


@dataclass(frozen=True)
class ItemOut:
    key: str
    payload: str
    rev: int


@dataclass(frozen=True)
class PutResult:
    accepted: int
    skipped: int
    rev: int


@dataclass(frozen=True)
class SyncLimits:
    max_items: int
    max_bytes: int


@dataclass(frozen=True)
class Link:
    provider: str
    provider_uid: str
    username: str
    verified_at: datetime


@dataclass(frozen=True)
class Challenge:
    provider: str
    username: str
    code: str
    expires_at: datetime


class Store(ABC):
    # ----- пользователи -----
    @abstractmethod
    def login_google(self, sub: str, email: str, now: datetime) -> User: ...

    @abstractmethod
    def get_user(self, user_id: str) -> User | None: ...

    @abstractmethod
    def providers(self, user_id: str) -> list[str]: ...

    @abstractmethod
    def identity_subs(self, user_id: str, provider: str) -> list[str]: ...

    @abstractmethod
    def delete_user(self, user_id: str) -> bool: ...

    # ----- refresh-токены -----
    @abstractmethod
    def create_refresh(self, user_id: str, family_id: str, token_hash: str, expires_at: datetime,
                       now: datetime) -> None: ...

    @abstractmethod
    def rotate_refresh(self, old_hash: str, new_hash: str, new_expires_at: datetime,
                       now: datetime) -> RotateResult: ...

    @abstractmethod
    def revoke_family_by_hash(self, token_hash: str, now: datetime) -> None: ...

    @abstractmethod
    def cleanup(self, now: datetime, revoked_grace_days: int) -> dict[str, int]: ...

    # ----- синхронизация -----
    @abstractmethod
    def put_items(self, user_id: str, kind: str, items: list[ItemIn], now: datetime,
                  limits: SyncLimits) -> PutResult: ...

    @abstractmethod
    def list_items(self, user_id: str, kind: str, after: int, limit: int) -> tuple[list[ItemOut], bool]: ...

    @abstractmethod
    def status(self, user_id: str) -> tuple[int, int]: ...

    # ----- привязка шахматных аккаунтов -----
    @abstractmethod
    def list_links(self, user_id: str) -> list[Link]: ...

    @abstractmethod
    def put_challenge(self, user_id: str, challenge: Challenge) -> None:
        """Один активный challenge на (user, provider): новый заменяет старый."""

    @abstractmethod
    def get_challenge(self, user_id: str, provider: str) -> Challenge | None: ...

    @abstractmethod
    def link_account(self, user_id: str, provider: str, provider_uid: str, username: str, now: datetime,
                     quarantine: timedelta, used_code: str | None = None) -> Link:
        """Атомарно: привязывает аккаунт и удаляет challenge с кодом used_code.
        Бросает UserGone, ProviderAlreadyLinked, LinkConflict, LinkLocked."""

    @abstractmethod
    def unlink_account(self, user_id: str, provider: str, now: datetime, cooldown: timedelta) -> bool:
        """Атомарно: удаляет привязку и запоминает отвязку. False, если привязки нет. Бросает LinkLocked."""

    def ping(self) -> None:  # проверка живости (для /health)
        return None


class MemoryStore(Store):
    def __init__(self) -> None:
        self._lock = threading.RLock()
        self.users: dict[str, dict] = {}
        self.identities: dict[tuple[str, str], dict] = {}
        self.refresh: dict[str, dict] = {}
        self.items: dict[tuple[str, str, str], dict] = {}
        self.links: dict[tuple[str, str], Link] = {}  # (user_id, provider)
        self.challenges: dict[tuple[str, str], Challenge] = {}  # (user_id, provider)
        self.unlinks: dict[tuple[str, str], tuple[str, datetime]] = {}  # (provider, uid) -> (user_id, когда)

    # ----- пользователи -----
    def _user(self, uid: str) -> User:
        u = self.users[uid]
        return User(uid, u["email"], u["verified"], u["sync_rev"])

    def _remove_user(self, uid: str) -> None:
        self.users.pop(uid, None)
        for k in [k for k, v in self.identities.items() if v["user_id"] == uid]:
            del self.identities[k]
        for k in [k for k, v in self.refresh.items() if v["user_id"] == uid]:
            del self.refresh[k]
        for k in [k for k in self.items if k[0] == uid]:
            del self.items[k]
        # как каскад в MySQL; chess_unlinks без внешнего ключа и переживает удаление пользователя
        for table in (self.links, self.challenges):
            for k in [k for k in table if k[0] == uid]:
                del table[k]

    def _create(self, sub: str, email: str, now: datetime) -> str:
        uid = str(uuid.uuid4())
        self.users[uid] = {"email": email, "verified": now, "sync_rev": 0, "created": now, "last_login": now}
        self.identities[("google", sub)] = {"user_id": uid, "email": email}
        return uid

    def login_google(self, sub: str, email: str, now: datetime) -> User:
        with self._lock:
            ident = self.identities.get(("google", sub))
            if ident:
                self.users[ident["user_id"]]["last_login"] = now
                return self._user(ident["user_id"])
            existing = next((i for i, u in self.users.items() if u["email"] == email), None)
            if existing:
                if self.users[existing]["verified"] is not None:
                    self.identities[("google", sub)] = {"user_id": existing, "email": email}
                    self.users[existing]["last_login"] = now
                    return self._user(existing)
                self._remove_user(existing)  # предварительная регистрация без подтверждения: не доверяем
            return self._user(self._create(sub, email, now))

    # служебное для тестов: пользователь с неподтверждённой почтой (как после будущей регистрации по почте)
    def add_unverified_user(self, email: str, now: datetime) -> str:
        with self._lock:
            uid = str(uuid.uuid4())
            self.users[uid] = {"email": email, "verified": None, "sync_rev": 0, "created": now, "last_login": None}
            return uid

    def get_user(self, user_id: str) -> User | None:
        with self._lock:
            return self._user(user_id) if user_id in self.users else None

    def providers(self, user_id: str) -> list[str]:
        with self._lock:
            return sorted({p for (p, _), v in self.identities.items() if v["user_id"] == user_id})

    def identity_subs(self, user_id: str, provider: str) -> list[str]:
        with self._lock:
            return [s for (p, s), v in self.identities.items() if p == provider and v["user_id"] == user_id]

    def delete_user(self, user_id: str) -> bool:
        with self._lock:
            if user_id not in self.users:
                return False
            self._remove_user(user_id)
            return True

    # ----- refresh -----
    def create_refresh(self, user_id, family_id, token_hash, expires_at, now) -> None:
        with self._lock:
            if user_id not in self.users:
                raise UserGone()
            self.refresh[token_hash] = {"user_id": user_id, "family": family_id, "expires": expires_at,
                                        "revoked": None}

    def _revoke_family(self, family: str, now: datetime) -> None:
        for v in self.refresh.values():
            if v["family"] == family and v["revoked"] is None:
                v["revoked"] = now

    def rotate_refresh(self, old_hash, new_hash, new_expires_at, now) -> RotateResult:
        with self._lock:
            row = next((v for h, v in self.refresh.items() if hmac.compare_digest(h, old_hash)), None)
            if row is None:
                return RotateResult("invalid")
            if row["revoked"] is not None:
                self._revoke_family(row["family"], now)  # повторное предъявление: гасим всю цепочку
                return RotateResult("reuse")
            if row["expires"] <= now:
                return RotateResult("invalid")
            row["revoked"] = now
            self.refresh[new_hash] = {"user_id": row["user_id"], "family": row["family"],
                                      "expires": new_expires_at, "revoked": None}
            return RotateResult("ok", row["user_id"], row["family"])

    def revoke_family_by_hash(self, token_hash, now) -> None:
        with self._lock:
            row = self.refresh.get(token_hash)
            if row:
                self._revoke_family(row["family"], now)

    def cleanup(self, now, revoked_grace_days) -> dict[str, int]:
        with self._lock:
            grace = now - timedelta(days=revoked_grace_days)
            dead = [h for h, v in self.refresh.items()
                    if v["expires"] < now or (v["revoked"] is not None and v["revoked"] < grace)]
            for h in dead:
                del self.refresh[h]
            stale = [i for i, u in self.users.items()
                     if u["verified"] is None and u["created"] < now - timedelta(hours=24)]
            for i in stale:
                self._remove_user(i)
            return {"refresh_tokens": len(dead), "users": len(stale)}

    # ----- синхронизация -----
    def put_items(self, user_id, kind, items, now, limits) -> PutResult:
        with self._lock:
            if user_id not in self.users:
                raise UserGone()
            count, total = self._totals(user_id)
            count_after, total_after = count, total
            accepted: list[ItemIn] = []
            skipped = 0
            for it in items:
                ex = self.items.get((user_id, kind, it.key))
                new_len = len(it.payload.encode("utf-8"))
                if ex is not None:
                    if (it.client_updated_at is not None and ex["cua"] is not None
                            and it.client_updated_at < ex["cua"]):
                        skipped += 1
                        continue
                    total_after += new_len - len(ex["payload"].encode("utf-8"))
                else:
                    count_after += 1
                    total_after += new_len
                accepted.append(it)
            if count_after > limits.max_items and count_after > count:
                raise QuotaExceeded("items")
            if total_after > limits.max_bytes and total_after > total:
                raise QuotaExceeded("bytes")
            u = self.users[user_id]
            for it in accepted:
                u["sync_rev"] += 1
                old = self.items.get((user_id, kind, it.key))
                self.items[(user_id, kind, it.key)] = {
                    "rev": u["sync_rev"], "payload": it.payload, "cua": it.client_updated_at,
                    "created": old["created"] if old else now}
            return PutResult(len(accepted), skipped, u["sync_rev"])

    def list_items(self, user_id, kind, after, limit):
        with self._lock:
            rows = sorted(((v["rev"], k[2], v["payload"]) for k, v in self.items.items()
                           if k[0] == user_id and k[1] == kind and v["rev"] > after))
            page = rows[: limit + 1]
            has_more = len(page) > limit
            return [ItemOut(key, payload, rev) for rev, key, payload in page[:limit]], has_more

    def _totals(self, user_id: str) -> tuple[int, int]:
        rows = [v for k, v in self.items.items() if k[0] == user_id]
        return len(rows), sum(len(v["payload"].encode("utf-8")) for v in rows)

    def status(self, user_id):
        with self._lock:
            return self._totals(user_id)

    # ----- привязка шахматных аккаунтов -----
    def list_links(self, user_id):
        with self._lock:
            return sorted((v for k, v in self.links.items() if k[0] == user_id), key=lambda x: x.provider)

    def put_challenge(self, user_id, challenge) -> None:
        with self._lock:
            if user_id not in self.users:
                raise UserGone()
            self.challenges[(user_id, challenge.provider)] = replace(
                challenge, expires_at=challenge.expires_at.replace(microsecond=0))

    def get_challenge(self, user_id, provider):
        with self._lock:
            return self.challenges.get((user_id, provider))

    def link_account(self, user_id, provider, provider_uid, username, now, quarantine, used_code=None) -> Link:
        now = now.replace(microsecond=0)
        with self._lock:
            if user_id not in self.users:
                raise UserGone()
            mine = self.links.get((user_id, provider))
            if mine is not None:
                if mine.provider_uid != provider_uid:
                    raise ProviderAlreadyLinked()
                link = replace(mine, username=username)
            else:
                if any(k[1] == provider and v.provider_uid == provider_uid for k, v in self.links.items()):
                    raise LinkConflict()
                gone = self.unlinks.get((provider, provider_uid))
                if gone is not None and gone[0] != user_id:
                    left = lock_seconds_left(gone[1], quarantine, now)
                    if left:
                        raise LinkLocked(left)
                link = Link(provider, provider_uid, username, now)
            self.links[(user_id, provider)] = link
            ch = self.challenges.get((user_id, provider))
            if ch is not None and ch.code == used_code:
                del self.challenges[(user_id, provider)]
            return link

    def unlink_account(self, user_id, provider, now, cooldown) -> bool:
        now = now.replace(microsecond=0)
        with self._lock:
            if user_id not in self.users:
                raise UserGone()
            link = self.links.get((user_id, provider))
            if link is None:
                return False
            last = max((at for (p, _), (uid, at) in self.unlinks.items() if p == provider and uid == user_id),
                       default=None)
            if last is not None:
                left = lock_seconds_left(last, cooldown, now)
                if left:
                    raise LinkLocked(left)
            del self.links[(user_id, provider)]
            self.unlinks[(provider, link.provider_uid)] = (user_id, now)
            return True
