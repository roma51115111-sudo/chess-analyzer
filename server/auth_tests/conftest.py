import json
import os
import sys
import threading
from types import SimpleNamespace

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))  # .../server

import pytest  # noqa: E402

from auth.accounts import AccountService, to_utc_naive  # noqa: E402
from auth.api import Api, Request  # noqa: E402
from auth.config import Config  # noqa: E402
from auth.google_verify import GoogleIdentity, GoogleVerifier, GoogleVerifyError  # noqa: E402
from auth.links import HttpClient, HttpError, HttpResponse, LinkService  # noqa: E402
from auth.ratelimit import SlidingWindowLimiter  # noqa: E402
from auth.store import MemoryStore  # noqa: E402
from auth.sync import SyncService  # noqa: E402
from auth.tokens import AccessTokenSigner  # noqa: E402

T0 = 1_800_000_000.0  # фиксированное «сейчас» для тестов


class Clock:
    def __init__(self, t: float = T0) -> None:
        self.t = t

    def __call__(self) -> float:
        return self.t


def make_config(**over) -> Config:
    base = dict(app_env="dev", db_host="x", db_port=3306, db_name="x", db_user="x", db_password="x",
                jwt_private_key_path="/nonexistent", jwt_kid="test-kid",
                google_client_ids=("client-a.apps.googleusercontent.com",), sync_kinds=("analysis",), links_required="any")
    base.update(over)
    return Config(**base)


class FakeGoogleVerifier(GoogleVerifier):
    """Заменяет настоящую проверку Google: токен-строка -> заранее заданная личность или ошибка."""

    def __init__(self, clock: Clock) -> None:
        self.clock = clock
        self.table: dict[str, object] = {}

    def add(self, token: str, sub: str, email: str, *, iat: float | None = None, verified: bool = True) -> str:
        self.table[token] = GoogleIdentity(sub, email, verified, int(self.clock() if iat is None else iat))
        return token

    def fail(self, token: str, reason: str = "bad", unavailable: bool = False) -> str:
        self.table[token] = GoogleVerifyError(reason, unavailable=unavailable)
        return token

    def verify(self, id_token: str) -> GoogleIdentity:
        v = self.table.get(id_token)
        if v is None:
            raise GoogleVerifyError("unknown")
        if isinstance(v, Exception):
            raise v
        return v  # type: ignore[return-value]


class FakeHttpClient(HttpClient):
    """Заменяет lichess.org и api.chess.com. Запоминает вызовы; неизвестный chess.com-игрок -> 404."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, str, dict]] = []
        self.players: dict[str, dict] = {}  # ник chess.com -> профиль
        self.accounts: dict[str, dict] = {}  # токен Lichess -> аккаунт
        self.override: dict[tuple[str, str], object] = {}  # (метод, url) -> HttpResponse | HttpError

    def player(self, username: str, player_id: int, location: str | None = None) -> None:
        self.players[username] = {"player_id": player_id, "username": username}
        if location is not None:
            self.players[username]["location"] = location

    def lichess(self, token: str, uid: str, username: str | None = None) -> str:
        self.accounts[token] = {"id": uid, "username": username or uid}
        return token

    def request(self, method, url, headers):
        self.calls.append((method, url, dict(headers)))
        forced = self.override.get((method, url))
        if isinstance(forced, Exception):
            raise forced
        if forced is not None:
            return forced
        if url == "https://lichess.org/api/token" and method == "DELETE":
            return HttpResponse(204, b"")
        if url == "https://lichess.org/api/account":
            acc = self.accounts.get(headers["Authorization"].removeprefix("Bearer "))
            return HttpResponse(200, json.dumps(acc).encode()) if acc else HttpResponse(401, b"{}")
        prof = self.players.get(url.removeprefix("https://api.chess.com/pub/player/"))
        return HttpResponse(200, json.dumps(prof).encode()) if prof else HttpResponse(404, b"{}")


def build_system(store=None, clock=None, **cfg_over) -> SimpleNamespace:
    clock = clock or Clock()
    cfg = make_config(**cfg_over)
    store = store or MemoryStore()
    signer = AccessTokenSigner.generate(cfg.jwt_kid, cfg.access_ttl_seconds)
    google = FakeGoogleVerifier(clock)
    accounts = AccountService(cfg, store, signer, google, clock)
    sync = SyncService(cfg, store, clock)
    limiter = SlidingWindowLimiter(clock)
    http = FakeHttpClient()
    links = LinkService(cfg, store, http, limiter, clock)
    api = Api(cfg, accounts, sync, limiter, store, links)
    return SimpleNamespace(cfg=cfg, store=store, clock=clock, signer=signer, google=google, accounts=accounts,
                           sync=sync, limiter=limiter, api=api, http=http, links=links)


def call(sysm, method, path, body=None, token=None, query=None, ip="203.0.113.5", raw=None, headers=None):
    h = {}
    if token:
        h["authorization"] = f"Bearer {token}"
    if headers:
        h.update(headers)
    data = raw if raw is not None else (b"" if body is None else json.dumps(body).encode("utf-8"))
    return sysm.api.handle(Request(method, path, h, query or {}, data, ip))


def login(sysm, sub="g-sub-1", email="user@example.com", ip="203.0.113.5"):
    """Вход через Google (подставной) -> JSON с токенами."""
    tok = sysm.google.add(f"idtok-{sub}-{email}", sub, email)
    r = call(sysm, "POST", "/v1/auth/google", {"id_token": tok}, ip=ip)
    assert r.status == 200, r.body
    return r.body


def put_items(sysm, token, items, kind="analysis"):
    return call(sysm, "PUT", "/v1/sync/items", {"kind": kind, "items": items}, token=token)


def item(key, payload=None, cua=None):
    d = {"key": key, "payload": payload if payload is not None else {"k": key}}
    if cua:
        d["client_updated_at"] = cua
    return d


@pytest.fixture
def clock():
    return Clock()


@pytest.fixture
def system(clock):
    return build_system(clock=clock)


# ---------- MySQL (интеграционные тесты; без TEST_DB_* пропускаются) ----------
def mysql_settings():
    keys = ("TEST_DB_HOST", "TEST_DB_NAME", "TEST_DB_USER", "TEST_DB_PASSWORD")
    if not all(os.environ.get(k) for k in keys):
        return None
    return dict(host=os.environ["TEST_DB_HOST"], port=int(os.environ.get("TEST_DB_PORT", "3306")),
                database=os.environ["TEST_DB_NAME"], user=os.environ["TEST_DB_USER"],
                password=os.environ["TEST_DB_PASSWORD"])


def _prepare_mysql_schema(s) -> None:
    import pymysql

    if "test" not in s["database"].lower():
        raise RuntimeError("TEST_DB_NAME должен содержать 'test': тесты пересоздают таблицы")
    conn = pymysql.connect(host=s["host"], port=s["port"], user=s["user"], password=s["password"],
                           database=s["database"], charset="utf8mb4", autocommit=True)
    try:
        cur = conn.cursor()
        for t in ("chess_links", "link_challenges", "chess_unlinks", "user_items", "email_codes", "refresh_tokens", "identities", "users"):
            cur.execute(f"DROP TABLE IF EXISTS {t}")
        path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "auth", "schema.sql")
        text = "\n".join(line for line in open(path, encoding="utf-8").read().splitlines()
                         if not line.strip().startswith("--"))
        for stmt in text.split(";"):
            if stmt.strip():
                cur.execute(stmt)
    finally:
        conn.close()


@pytest.fixture
def store_factory():
    """Возвращает make(kind) -> Store. kind: 'memory' или 'mysql' (последний пропускается без TEST_DB_*)."""
    made = []

    def make(kind):
        if kind == "memory":
            return MemoryStore()
        s = mysql_settings()
        if s is None:
            pytest.skip("TEST_DB_* не заданы")
        from auth.store_mysql import MySQLStore

        _prepare_mysql_schema(s)
        st = MySQLStore(s["host"], s["port"], s["user"], s["password"], s["database"], pool_size=8)
        made.append(st)
        return st

    yield make
    for st in made:
        st.close()


def add_unverified_user(store, email, now):
    """Пользователь с неподтверждённой почтой (как будет после будущей регистрации по почте)."""
    if isinstance(store, MemoryStore):
        return store.add_unverified_user(email, now)
    import uuid

    uid = str(uuid.uuid4())
    with store._tx() as cur:
        cur.execute("INSERT INTO users (id, email, password_hash, email_verified_at, created_at, updated_at, "
                    "last_login_at, sync_rev) VALUES (%s, %s, NULL, NULL, %s, %s, NULL, 0)",
                    (uid, email, now.replace(microsecond=0), now.replace(microsecond=0)))
    return uid


def run_threads(n, fn):
    """Запускает fn(i) в n потоках одновременно, возвращает результаты (или исключения) по порядку."""
    results = [None] * n
    barrier = threading.Barrier(n)

    def worker(i):
        barrier.wait()
        try:
            results[i] = fn(i)
        except BaseException as e:  # noqa: BLE001
            results[i] = e

    ts = [threading.Thread(target=worker, args=(i,)) for i in range(n)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    return results
