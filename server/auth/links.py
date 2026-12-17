"""Привязка шахматных аккаунтов с подтверждением владения.

Lichess: клиент присылает OAuth-токен, ник берётся только из ответа Lichess.
Chess.com: игрок вписывает одноразовый код в поле location своего профиля, сервер читает его из публичного API.

Токены, коды, ники и ответы внешних API в лог не пишутся.
"""
from __future__ import annotations

import json
import logging
import re
import secrets
import time
from abc import ABC, abstractmethod
from dataclasses import dataclass
from datetime import timedelta
from typing import Any, Callable

from .accounts import to_utc_naive
from .config import Config
from .errors import (code_not_found, link_conflict, link_locked, player_not_found, provider_already_linked,
                     upstream_unavailable, validation_error)
from .ratelimit import SlidingWindowLimiter
from .store import Challenge, LinkConflict, LinkLocked, ProviderAlreadyLinked, Store, User
from .validation import normalize_chess_username

log = logging.getLogger("dkauth")

CHESSCOM = "chesscom"
LICHESS = "lichess"
PROVIDERS = (CHESSCOM, LICHESS)

LICHESS_ACCOUNT_URL = "https://lichess.org/api/account"
LICHESS_TOKEN_URL = "https://lichess.org/api/token"
CHESSCOM_PLAYER_URL = "https://api.chess.com/pub/player/"
CHESSCOM_USER_AGENT = "DarkKnight/1.0 (darknightchess2026@gmail.com)"

HTTP_TIMEOUT = 5.0
MAX_RESPONSE_BYTES = 256 * 1024

CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"  # без 0/O и 1/I/L
CODE_TTL = timedelta(minutes=30)
QUARANTINE = timedelta(days=30)  # чужой отвязанный аккаунт нельзя привязать
UNLINK_COOLDOWN = timedelta(days=30)  # не чаще одной отвязки на (user, provider)

_LICHESS_ID_RE = re.compile(r"[a-z0-9_-]{2,30}")
_LICHESS_NAME_RE = re.compile(r"[A-Za-z0-9_-]{2,30}")
_TOKEN_RE = re.compile(r"[A-Za-z0-9._~+/=-]+")


# ---------- HTTP-клиент ----------
class HttpError(Exception):
    """Ответ получить не удалось. reason: короткая причина для логов (без URL и заголовков)."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


@dataclass(frozen=True)
class HttpResponse:
    status: int
    body: bytes


class HttpClient(ABC):
    @abstractmethod
    def request(self, method: str, url: str, headers: dict[str, str]) -> HttpResponse:
        """Возвращает ответ с любым статусом или бросает HttpError."""


class RequestsHttpClient(HttpClient):
    """Таймаут 5 с (на соединение, на ожидание данных и на чтение тела в сумме), тело не больше 256 КБ,
    перенаправления не выполняются."""

    def __init__(self, timeout: float = HTTP_TIMEOUT, max_bytes: int = MAX_RESPONSE_BYTES) -> None:
        self._timeout = timeout
        self._max_bytes = max_bytes

    def request(self, method: str, url: str, headers: dict[str, str]) -> HttpResponse:
        import requests

        deadline = time.monotonic() + self._timeout
        try:
            with requests.Session() as session:
                session.trust_env = False  # иначе .netrc может подменить Authorization
                with session.request(method, url, headers=headers, timeout=self._timeout, stream=True,
                                     allow_redirects=False) as r:
                    body = bytearray()
                    while True:
                        # read1 отдаёт то, что уже пришло: медленная «капельная» отдача не обойдёт общий срок
                        chunk = r.raw.read1(16 * 1024, decode_content=True)
                        if time.monotonic() > deadline:
                            raise HttpError("timeout")
                        if not chunk:
                            break
                        body += chunk
                        if len(body) > self._max_bytes:
                            raise HttpError("too_large")
                    return HttpResponse(r.status_code, bytes(body))
        except HttpError:
            raise
        except Exception as e:  # noqa: BLE001: в тексте исключения могут быть URL с ником и заголовок с токеном
            raise HttpError(type(e).__name__) from None


# ---------- сервис ----------
def new_code() -> str:
    return "dk-" + "".join(secrets.choice(CODE_ALPHABET) for _ in range(6))


class LinkService:
    def __init__(self, cfg: Config, store: Store, http: HttpClient, limiter: SlidingWindowLimiter,
                 clock: Callable[[], float] = time.time) -> None:
        self.cfg = cfg
        self.store = store
        self.http = http
        self.limiter = limiter
        self.clock = clock

    def _now(self):
        return to_utc_naive(self.clock()).replace(microsecond=0)

    # ----- состояние для /me -----
    def state(self, user: User) -> dict:
        links = self.store.list_links(user.id)
        have = {x.provider for x in links}
        need_all = self.cfg.links_required == "all"
        return {
            "links": [{"provider": x.provider, "username": x.username,
                       "verified_at": x.verified_at.isoformat() + "Z"} for x in links],
            "required": self.cfg.links_required,
            "ready": have >= set(PROVIDERS) if need_all else bool(have & set(PROVIDERS)),
            "plan": "free",
        }

    # ----- внешние API -----
    def _upstream_failed(self, service: str, reason: str):
        log.warning("внешний API %s: %s", service, reason)
        return upstream_unavailable()

    def _fetch(self, service: str, url: str, headers: dict[str, str]) -> HttpResponse:
        try:
            resp = self.http.request("GET", url, {"Accept": "application/json", **headers})
        except HttpError as e:
            raise self._upstream_failed(service, e.reason) from None
        if len(resp.body) > MAX_RESPONSE_BYTES:
            raise self._upstream_failed(service, "too_large")
        return resp

    def _json_object(self, service: str, resp: HttpResponse) -> dict[str, Any]:
        if resp.status != 200:
            raise self._upstream_failed(service, f"status {resp.status}")
        try:
            data = json.loads(resp.body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError, RecursionError):
            raise self._upstream_failed(service, "not json") from None
        if not isinstance(data, dict):
            raise self._upstream_failed(service, "bad format")
        return data

    def _chesscom_player(self, username: str) -> dict[str, Any]:
        """username уже нормализован, поэтому его можно подставлять в путь."""
        self.limiter.check("out:chesscom", self.cfg.rate_chesscom_per_min)
        resp = self._fetch(CHESSCOM, CHESSCOM_PLAYER_URL + username, {"User-Agent": CHESSCOM_USER_AGENT})
        if resp.status in (404, 410):
            raise player_not_found()
        data = self._json_object(CHESSCOM, resp)
        player_id, location = data.get("player_id"), data.get("location")
        if type(player_id) is not int or not 0 < player_id < 2**63:  # type(): bool не годится
            raise self._upstream_failed(CHESSCOM, "bad format")
        if location is not None and not isinstance(location, str):
            raise self._upstream_failed(CHESSCOM, "bad format")
        return data

    # ----- привязка -----
    def _link(self, user: User, provider: str, provider_uid: str, username: str,
              used_code: str | None = None) -> None:
        try:
            self.store.link_account(user.id, provider, provider_uid, username, self._now(), QUARANTINE, used_code)
        except ProviderAlreadyLinked:
            raise provider_already_linked() from None
        except LinkConflict:
            raise link_conflict() from None
        except LinkLocked as e:
            raise link_locked(e.retry_after, "Этот аккаунт недавно отвязал другой пользователь. "
                                             "Привязать его можно позже.") from None

    def link_lichess(self, user: User, access_token: str) -> None:
        if not _TOKEN_RE.fullmatch(access_token):
            raise validation_error("access_token", "Недопустимый токен Lichess.")
        auth = {"Authorization": f"Bearer {access_token}"}
        resp = self._fetch(LICHESS, LICHESS_ACCOUNT_URL, auth)
        if resp.status == 401:
            raise validation_error("access_token", "Lichess не принял токен. Войдите в Lichess ещё раз.")
        data = self._json_object(LICHESS, resp)
        uid, name = data.get("id"), data.get("username")
        if not (isinstance(uid, str) and _LICHESS_ID_RE.fullmatch(uid)
                and isinstance(name, str) and _LICHESS_NAME_RE.fullmatch(name)):
            raise self._upstream_failed(LICHESS, "bad format")
        # токен больше не нужен, чем бы ни кончилась привязка
        self._revoke_lichess(auth)
        self._link(user, LICHESS, uid, name)

    def _revoke_lichess(self, auth: dict[str, str]) -> None:
        try:
            status = self.http.request("DELETE", LICHESS_TOKEN_URL, auth).status
        except HttpError as e:
            log.warning("lichess: токен не отозван (%s)", e.reason)
            return
        if not 200 <= status < 300:
            log.warning("lichess: токен не отозван (status %s)", status)

    def chesscom_challenge(self, user: User, username: str) -> dict:
        self.limiter.check(f"links:challenge:{user.id}", self.cfg.rate_link_challenge_per_min)
        username = normalize_chess_username(username)
        self._chesscom_player(username)
        code = new_code()
        self.store.put_challenge(user.id, Challenge(CHESSCOM, username, code, self._now() + CODE_TTL))
        return {"code": code, "expires_in": int(CODE_TTL.total_seconds())}

    def chesscom_verify(self, user: User, username: str) -> None:
        self.limiter.check(f"links:verify:{user.id}", self.cfg.rate_link_verify_per_min)
        username = normalize_chess_username(username)
        ch = self.store.get_challenge(user.id, CHESSCOM)
        if ch is None or ch.expires_at <= self._now() or ch.username != username:
            # повтор успешного verify: challenge уже удалён, а этот ник уже привязан к этому пользователю
            if any(x.provider == CHESSCOM and x.username == username for x in self.store.list_links(user.id)):
                return
            raise code_not_found("Для этого ника нет действующего кода. Получите новый код.")
        data = self._chesscom_player(username)
        if ch.code.lower() not in (data.get("location") or "").lower():
            raise code_not_found("Код в профиле не найден. Профиль может обновляться несколько минут, "
                                 "повторите через минуту.")
        self._link(user, CHESSCOM, str(data["player_id"]), username, used_code=ch.code)

    def unlink(self, user: User, provider: str) -> None:
        if provider not in PROVIDERS:
            raise validation_error("provider", "Поле «provider»: chesscom или lichess.")
        try:
            self.store.unlink_account(user.id, provider, self._now(), UNLINK_COOLDOWN)
        except LinkLocked as e:
            raise link_locked(e.retry_after, "Отвязывать аккаунт этой платформы можно не чаще раза в 30 дней.") \
                from None
