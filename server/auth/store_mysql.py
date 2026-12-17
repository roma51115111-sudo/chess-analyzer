"""MySQL-реализация Store (PyMySQL, без ORM, только параметризованные запросы, без DDL)."""
from __future__ import annotations

import contextlib
import hmac
import queue
import uuid
from datetime import datetime, timedelta

import pymysql
from pymysql.err import IntegrityError, InterfaceError, MySQLError, OperationalError

from .store import (Challenge, ItemIn, ItemOut, Link, LinkConflict, LinkLocked, ProviderAlreadyLinked, PutResult,
                    QuotaExceeded, RotateResult, Store, StoreError, SyncLimits, User, UserGone, lock_seconds_left)

_DUP_ENTRY = 1062
_FK_FAIL = 1452
_DEADLOCK = 1213


def _sec(dt: datetime) -> datetime:
    return dt.replace(microsecond=0)


class _Pool:
    """Небольшой пул соединений: PyMySQL-соединение нельзя использовать из двух потоков одновременно."""

    def __init__(self, factory, size: int) -> None:
        self._factory = factory
        self._q: queue.LifoQueue = queue.LifoQueue()
        for _ in range(size):
            self._q.put(None)  # None = соединение ещё не открыто

    def acquire(self, timeout: float = 5.0):
        try:
            slot = self._q.get(timeout=timeout)
        except queue.Empty:
            raise StoreError("pool_exhausted") from None
        try:
            if slot is None:
                return self._factory()
            try:
                slot.ping(reconnect=True)
                return slot
            except Exception:
                with contextlib.suppress(Exception):
                    slot.close()
                return self._factory()
        except BaseException:
            self._q.put(None)
            raise

    def release(self, conn, broken: bool) -> None:
        if broken:
            with contextlib.suppress(Exception):
                conn.close()
            self._q.put(None)
        else:
            self._q.put(conn)

    def close(self) -> None:
        while True:
            try:
                c = self._q.get_nowait()
            except queue.Empty:
                break
            if c is not None:
                with contextlib.suppress(Exception):
                    c.close()


class MySQLStore(Store):
    def __init__(self, host: str, port: int, user: str, password: str, database: str, pool_size: int = 8) -> None:
        def connect():
            try:
                return pymysql.connect(
                    host=host, port=port, user=user, password=password, database=database,
                    charset="utf8mb4", autocommit=False, connect_timeout=5, read_timeout=20, write_timeout=20,
                    init_command="SET time_zone = '+00:00'",
                )
            except MySQLError as e:
                raise StoreError(f"connect errno {e.args[0] if e.args else '?'}") from None

        self._pool = _Pool(connect, pool_size)

    def close(self) -> None:
        self._pool.close()

    @contextlib.contextmanager
    def _tx(self):
        conn = self._pool.acquire()
        broken = False
        try:
            conn.begin()
            cur = conn.cursor()
            try:
                yield cur
            finally:
                cur.close()
            conn.commit()
        except BaseException as e:
            try:
                conn.rollback()
            except Exception:
                broken = True
            if isinstance(e, (OperationalError, InterfaceError)):
                broken = True
            raise
        finally:
            self._pool.release(conn, broken)

    def _run(self, fn, allow_integrity: bool = False):
        """Превращает ошибки MySQL в StoreError без текста запроса и данных."""
        try:
            return fn()
        except (UserGone, QuotaExceeded, StoreError):
            raise
        except IntegrityError:
            if allow_integrity:
                raise
            raise StoreError("integrity") from None
        except MySQLError as e:
            raise StoreError(f"mysql errno {e.args[0] if e.args else '?'}") from None

    def _run_retry(self, fn, attempts: int = 5, allow_integrity: bool = False):
        """_run с повтором всей транзакции при deadlock: MySQL откатил её целиком, повтор безопасен."""
        def go():
            for attempt in range(1, attempts + 1):
                try:
                    return fn()
                except OperationalError as e:
                    if attempt == attempts or not (e.args and e.args[0] == _DEADLOCK):
                        raise
        return self._run(go, allow_integrity=allow_integrity)

    def ping(self) -> None:
        def go():
            with self._tx() as cur:
                cur.execute("SELECT 1")
        self._run(go)

    # ----- пользователи -----
    def login_google(self, sub: str, email: str, now: datetime) -> User:
        now = _sec(now)
        for attempt in range(3):
            try:
                return self._run_retry(lambda: self._login_google_tx(sub, email, now), allow_integrity=True)
            except IntegrityError as e:
                if e.args and e.args[0] == _DUP_ENTRY and attempt < 2:
                    continue  # параллельный первый вход: повторяем, теперь связка уже есть
                raise StoreError(f"mysql errno {e.args[0] if e.args else '?'}") from None
        raise StoreError("login retry exhausted")

    def _login_google_tx(self, sub: str, email: str, now: datetime) -> User:
        with self._tx() as cur:
            cur.execute(
                "SELECT u.id, u.email, u.email_verified_at, u.sync_rev FROM identities i "
                "JOIN users u ON u.id = i.user_id WHERE i.provider = 'google' AND i.provider_user_id = %s",
                (sub,))
            row = cur.fetchone()
            if row:
                cur.execute("UPDATE users SET last_login_at = %s WHERE id = %s", (now, row[0]))
                return User(row[0], row[1], row[2], int(row[3]))

            cur.execute("SELECT id, email_verified_at FROM users WHERE email = %s FOR UPDATE", (email,))
            ex = cur.fetchone()
            if ex and ex[1] is not None:
                cur.execute(
                    "INSERT INTO identities (user_id, provider, provider_user_id, email, created_at) "
                    "VALUES (%s, 'google', %s, %s, %s)", (ex[0], sub, email, now))
                cur.execute("UPDATE users SET last_login_at = %s WHERE id = %s", (now, ex[0]))
                cur.execute("SELECT id, email, email_verified_at, sync_rev FROM users WHERE id = %s", (ex[0],))
                r = cur.fetchone()
                return User(r[0], r[1], r[2], int(r[3]))
            if ex:  # почта не подтверждена: такую запись не связываем, а удаляем (защита от захвата аккаунта)
                cur.execute("DELETE FROM users WHERE id = %s", (ex[0],))

            uid = str(uuid.uuid4())
            cur.execute(
                "INSERT INTO users (id, email, password_hash, email_verified_at, created_at, updated_at, "
                "last_login_at, sync_rev) VALUES (%s, %s, NULL, %s, %s, %s, %s, 0)",
                (uid, email, now, now, now, now))
            cur.execute(
                "INSERT INTO identities (user_id, provider, provider_user_id, email, created_at) "
                "VALUES (%s, 'google', %s, %s, %s)", (uid, sub, email, now))
            return User(uid, email, now, 0)

    def get_user(self, user_id: str) -> User | None:
        def go():
            with self._tx() as cur:
                cur.execute("SELECT id, email, email_verified_at, sync_rev FROM users WHERE id = %s", (user_id,))
                r = cur.fetchone()
                return User(r[0], r[1], r[2], int(r[3])) if r else None
        return self._run(go)

    def providers(self, user_id: str) -> list[str]:
        def go():
            with self._tx() as cur:
                cur.execute("SELECT DISTINCT provider FROM identities WHERE user_id = %s ORDER BY provider",
                            (user_id,))
                return [r[0] for r in cur.fetchall()]
        return self._run(go)

    def identity_subs(self, user_id: str, provider: str) -> list[str]:
        def go():
            with self._tx() as cur:
                cur.execute("SELECT provider_user_id FROM identities WHERE user_id = %s AND provider = %s",
                            (user_id, provider))
                return [r[0] for r in cur.fetchall()]
        return self._run(go)

    def delete_user(self, user_id: str) -> bool:
        def go():
            with self._tx() as cur:
                cur.execute("DELETE FROM users WHERE id = %s", (user_id,))  # остальное удаляет каскад
                return cur.rowcount > 0
        return self._run(go)

    # ----- refresh -----
    def create_refresh(self, user_id, family_id, token_hash, expires_at, now) -> None:
        def go():
            try:
                with self._tx() as cur:
                    cur.execute(
                        "INSERT INTO refresh_tokens (user_id, family_id, token_hash, expires_at, revoked_at, "
                        "created_at) VALUES (%s, %s, %s, %s, NULL, %s)",
                        (user_id, family_id, token_hash, _sec(expires_at), _sec(now)))
            except IntegrityError as e:
                if e.args and e.args[0] == _FK_FAIL:
                    raise UserGone() from None
                raise
        self._run(go)

    def rotate_refresh(self, old_hash, new_hash, new_expires_at, now) -> RotateResult:
        now = _sec(now)

        def go():
            with self._tx() as cur:
                cur.execute(
                    "SELECT id, user_id, family_id, expires_at, revoked_at, token_hash FROM refresh_tokens "
                    "WHERE token_hash = %s FOR UPDATE", (old_hash,))
                row = cur.fetchone()
                if row is None or not hmac.compare_digest(str(row[5]), old_hash):
                    return RotateResult("invalid")
                rid, uid, fam, expires, revoked = row[0], row[1], row[2], row[3], row[4]
                if revoked is not None:
                    cur.execute("UPDATE refresh_tokens SET revoked_at = %s WHERE family_id = %s "
                                "AND revoked_at IS NULL", (now, fam))
                    return RotateResult("reuse")  # транзакция фиксируется: цепочка погашена
                if expires <= now:
                    return RotateResult("invalid")
                cur.execute("UPDATE refresh_tokens SET revoked_at = %s WHERE id = %s", (now, rid))
                cur.execute(
                    "INSERT INTO refresh_tokens (user_id, family_id, token_hash, expires_at, revoked_at, "
                    "created_at) VALUES (%s, %s, %s, %s, NULL, %s)",
                    (uid, fam, new_hash, _sec(new_expires_at), now))
                return RotateResult("ok", uid, fam)
        return self._run(go)

    def revoke_family_by_hash(self, token_hash, now) -> None:
        def go():
            with self._tx() as cur:
                cur.execute("SELECT family_id FROM refresh_tokens WHERE token_hash = %s", (token_hash,))
                row = cur.fetchone()
                if row:
                    cur.execute("UPDATE refresh_tokens SET revoked_at = %s WHERE family_id = %s "
                                "AND revoked_at IS NULL", (_sec(now), row[0]))
        self._run(go)

    def cleanup(self, now, revoked_grace_days) -> dict[str, int]:
        now = _sec(now)
        grace = now - timedelta(days=revoked_grace_days)
        day = now - timedelta(hours=24)
        out = {"refresh_tokens": 0, "users": 0}

        def batch(sql: str, params: tuple, name: str) -> None:
            while True:
                def go():
                    with self._tx() as cur:
                        cur.execute(sql, params)
                        return cur.rowcount
                n = self._run(go)
                out[name] += n
                if n < 5000:
                    return

        batch("DELETE FROM refresh_tokens WHERE expires_at < %s OR (revoked_at IS NOT NULL AND revoked_at < %s) "
              "LIMIT 5000", (now, grace), "refresh_tokens")
        batch("DELETE FROM users WHERE email_verified_at IS NULL AND created_at < %s LIMIT 5000", (day,), "users")
        return out

    # ----- синхронизация -----
    def put_items(self, user_id, kind, items: list[ItemIn], now, limits: SyncLimits) -> PutResult:
        now = _sec(now)

        def go():
            with self._tx() as cur:
                cur.execute("SELECT sync_rev FROM users WHERE id = %s FOR UPDATE", (user_id,))
                row = cur.fetchone()
                if row is None:
                    raise UserGone()
                rev0 = int(row[0])
                cur.execute("SELECT COUNT(*), COALESCE(SUM(LENGTH(payload)), 0) FROM user_items WHERE user_id = %s",
                            (user_id,))
                c = cur.fetchone()
                count, total = int(c[0]), int(c[1])

                existing: dict[str, tuple[datetime | None, int]] = {}
                if items:
                    marks = ",".join(["%s"] * len(items))
                    cur.execute(
                        "SELECT item_key, client_updated_at, LENGTH(payload) FROM user_items "
                        f"WHERE user_id = %s AND kind = %s AND item_key IN ({marks}) FOR UPDATE",
                        (user_id, kind, *[it.key for it in items]))
                    for k, cua, ln in cur.fetchall():
                        existing[k] = (cua, int(ln))

                count_after, total_after = count, total
                accepted: list[ItemIn] = []
                skipped = 0
                for it in items:
                    new_len = len(it.payload.encode("utf-8"))
                    ex = existing.get(it.key)
                    if ex is not None:
                        if (it.client_updated_at is not None and ex[0] is not None
                                and it.client_updated_at < ex[0]):
                            skipped += 1
                            continue
                        total_after += new_len - ex[1]
                    else:
                        count_after += 1
                        total_after += new_len
                    accepted.append(it)
                if count_after > limits.max_items and count_after > count:
                    raise QuotaExceeded("items")
                if total_after > limits.max_bytes and total_after > total:
                    raise QuotaExceeded("bytes")
                if not accepted:
                    return PutResult(0, skipped, rev0)

                n = len(accepted)
                cur.execute("UPDATE users SET sync_rev = LAST_INSERT_ID(sync_rev + %s) WHERE id = %s", (n, user_id))
                cur.execute("SELECT LAST_INSERT_ID()")
                rev_end = int(cur.fetchone()[0])
                rev = rev_end - n
                for it in accepted:
                    rev += 1
                    cur.execute(
                        "INSERT INTO user_items (user_id, kind, item_key, rev, payload, client_updated_at, "
                        "created_at, updated_at) VALUES (%s, %s, %s, %s, %s, %s, %s, %s) "
                        "ON DUPLICATE KEY UPDATE rev = VALUES(rev), payload = VALUES(payload), "
                        "client_updated_at = VALUES(client_updated_at), updated_at = VALUES(updated_at)",
                        (user_id, kind, it.key, rev, it.payload, it.client_updated_at, now, now))
                return PutResult(n, skipped, rev_end)
        return self._run(go)

    def list_items(self, user_id, kind, after, limit):
        def go():
            with self._tx() as cur:
                cur.execute(
                    "SELECT item_key, payload, rev FROM user_items WHERE user_id = %s AND kind = %s AND rev > %s "
                    "ORDER BY rev ASC LIMIT %s", (user_id, kind, after, limit + 1))
                rows = cur.fetchall()
                has_more = len(rows) > limit
                return [ItemOut(r[0], r[1], int(r[2])) for r in rows[:limit]], has_more
        return self._run(go)

    def status(self, user_id):
        def go():
            with self._tx() as cur:
                cur.execute("SELECT COUNT(*), COALESCE(SUM(LENGTH(payload)), 0) FROM user_items WHERE user_id = %s",
                            (user_id,))
                r = cur.fetchone()
                return int(r[0]), int(r[1])
        return self._run(go)

    # ----- привязка шахматных аккаунтов -----
    @staticmethod
    def _lock_user(cur, user_id: str) -> None:
        """Выстраивает в очередь операции одного пользователя (два запроса сразу не обойдут проверки)."""
        cur.execute("SELECT id FROM users WHERE id = %s FOR UPDATE", (user_id,))
        if cur.fetchone() is None:
            raise UserGone()

    def list_links(self, user_id):
        def go():
            with self._tx() as cur:
                cur.execute("SELECT provider, provider_uid, username, verified_at FROM chess_links "
                            "WHERE user_id = %s ORDER BY provider", (user_id,))
                return [Link(*r) for r in cur.fetchall()]
        return self._run(go)

    def put_challenge(self, user_id, challenge: Challenge) -> None:
        def go():
            try:
                with self._tx() as cur:
                    cur.execute(
                        "INSERT INTO link_challenges (user_id, provider, username, code, expires_at) "
                        "VALUES (%s, %s, %s, %s, %s) ON DUPLICATE KEY UPDATE username = VALUES(username), "
                        "code = VALUES(code), expires_at = VALUES(expires_at)",
                        (user_id, challenge.provider, challenge.username, challenge.code,
                         _sec(challenge.expires_at)))
            except IntegrityError as e:
                if e.args and e.args[0] == _FK_FAIL:
                    raise UserGone() from None
                raise
        self._run_retry(go)

    def get_challenge(self, user_id, provider):
        def go():
            with self._tx() as cur:
                cur.execute("SELECT provider, username, code, expires_at FROM link_challenges "
                            "WHERE user_id = %s AND provider = %s", (user_id, provider))
                r = cur.fetchone()
                return Challenge(*r) if r else None
        return self._run(go)

    def link_account(self, user_id, provider, provider_uid, username, now, quarantine, used_code=None) -> Link:
        now = _sec(now)

        def go():
            with self._tx() as cur:
                self._lock_user(cur, user_id)
                # без FOR UPDATE: строки пользователя уже защищены блокировкой выше, а блокировка пустого места
                # в индексе приводила бы к deadlock между разными пользователями
                cur.execute("SELECT provider_uid, verified_at FROM chess_links WHERE user_id = %s AND provider = %s",
                            (user_id, provider))
                mine = cur.fetchone()
                if mine:
                    if mine[0] != provider_uid:
                        raise ProviderAlreadyLinked()
                    cur.execute("UPDATE chess_links SET username = %s WHERE user_id = %s AND provider = %s",
                                (username, user_id, provider))
                    link = Link(provider, provider_uid, username, mine[1])
                else:
                    try:
                        cur.execute("INSERT INTO chess_links (user_id, provider, provider_uid, username, verified_at) "
                                    "VALUES (%s, %s, %s, %s, %s)", (user_id, provider, provider_uid, username, now))
                    except IntegrityError as e:
                        if e.args and e.args[0] == _DUP_ENTRY:
                            raise LinkConflict() from None
                        raise
                    # Карантин проверяется ПОСЛЕ вставки и блокирующим чтением. Если прежний владелец прямо сейчас
                    # отвязывает этот аккаунт, вставка дождётся его коммита, и здесь уже будет видна запись об
                    # отвязке. Проверка до вставки пропустила бы её.
                    cur.execute("SELECT user_id, unlinked_at FROM chess_unlinks "
                                "WHERE provider = %s AND provider_uid = %s FOR SHARE", (provider, provider_uid))
                    gone = cur.fetchone()
                    if gone and gone[0] != user_id:
                        left = lock_seconds_left(gone[1], quarantine, now)
                        if left:
                            raise LinkLocked(left)  # исключение откатывает вставку
                    link = Link(provider, provider_uid, username, now)
                if used_code is not None:
                    cur.execute("DELETE FROM link_challenges WHERE user_id = %s AND provider = %s AND code = %s",
                                (user_id, provider, used_code))
                return link
        return self._run_retry(go)

    def unlink_account(self, user_id, provider, now, cooldown) -> bool:
        now = _sec(now)

        def go():
            with self._tx() as cur:
                self._lock_user(cur, user_id)
                cur.execute("SELECT provider_uid FROM chess_links WHERE user_id = %s AND provider = %s",
                            (user_id, provider))
                row = cur.fetchone()
                if row is None:
                    return False
                cur.execute("SELECT MAX(unlinked_at) FROM chess_unlinks WHERE user_id = %s AND provider = %s",
                            (user_id, provider))
                last = cur.fetchone()[0]
                if last is not None:
                    left = lock_seconds_left(last, cooldown, now)
                    if left:
                        raise LinkLocked(left)
                cur.execute("DELETE FROM chess_links WHERE user_id = %s AND provider = %s", (user_id, provider))
                cur.execute("INSERT INTO chess_unlinks (provider, provider_uid, user_id, unlinked_at) "
                            "VALUES (%s, %s, %s, %s) ON DUPLICATE KEY UPDATE user_id = VALUES(user_id), "
                            "unlinked_at = VALUES(unlinked_at)", (provider, row[0], user_id, now))
                return True
        return self._run_retry(go)

