import logging

import pytest

from auth.api import resolve_client_ip, safe_exc_summary
from auth.config import Config, ConfigError
from auth.errors import ApiError
from auth.ratelimit import SlidingWindowLimiter
from auth.store import MemoryStore
from conftest import Clock, build_system, call, item, login, put_items


# ---------- лимитер ----------
def test_sliding_window():
    c = Clock(1000.0)
    lim = SlidingWindowLimiter(c)
    for _ in range(3):
        lim.check("k", 3)
    with pytest.raises(ApiError) as ei:
        lim.check("k", 3)
    assert ei.value.status == 429 and ei.value.retry_after == 60
    c.t += 30
    with pytest.raises(ApiError) as ei:
        lim.check("k", 3)
    assert ei.value.retry_after == 30
    c.t += 31  # старые запросы вышли из окна
    lim.check("k", 3)
    lim.check("other", 3)  # другие ключи не затронуты


def test_limiter_purge_and_key_cap():
    c = Clock(0.0)
    lim = SlidingWindowLimiter(c, max_keys=10)
    for i in range(10):
        lim.check(f"k{i}", 5)
    assert len(lim) == 10
    c.t += 120
    lim.purge()
    assert len(lim) == 0
    for i in range(30):  # переполнение не роняет сервис и не растёт бесконечно
        lim.check(f"n{i}", 5)
    assert len(lim) <= 10


def test_ip_limit_on_auth_endpoints_and_separate_per_ip():
    s = build_system(rate_auth_ip_per_min=5)
    for _ in range(5):
        assert call(s, "POST", "/v1/auth/refresh", {"refresh_token": "x" * 43}, ip="198.51.100.1").status == 401
    r = call(s, "POST", "/v1/auth/refresh", {"refresh_token": "x" * 43}, ip="198.51.100.1")
    assert r.status == 429 and r.headers["Retry-After"] and r.body["error"]["code"] == "rate_limited"
    assert call(s, "POST", "/v1/auth/refresh", {"refresh_token": "x" * 43}, ip="198.51.100.2").status == 401


def test_ip_limit_on_sync():
    s = build_system(rate_ip_per_min=4)
    for _ in range(4):
        call(s, "GET", "/v1/sync/status", ip="198.51.100.9")
    assert call(s, "GET", "/v1/sync/status", ip="198.51.100.9").status == 429


# ---------- IP клиента ----------
def test_xff_trusted_only_from_localhost():
    assert resolve_client_ip("127.0.0.1", "9.9.9.9") == "9.9.9.9"
    assert resolve_client_ip("::1", "2001:db8::1") == "2001:db8::1"
    assert resolve_client_ip("127.0.0.1", "6.6.6.6, 9.9.9.9") == "9.9.9.9"  # левее мог дописать клиент
    assert resolve_client_ip("203.0.113.7", "9.9.9.9") == "203.0.113.7"  # не от nginx: игнорируем
    assert resolve_client_ip("127.0.0.1", "not-an-ip") == "127.0.0.1"
    assert resolve_client_ip("127.0.0.1", None) == "127.0.0.1"
    assert resolve_client_ip(None, None) == "unknown"


# ---------- общий вид ответов ----------
def test_every_response_is_no_store_and_errors_have_russian_message(system):
    t = login(system)
    cases = [("GET", "/v1/auth/me", None, t["access_token"]), ("GET", "/v1/auth/me", None, None),
             ("GET", "/v1/nope", None, None), ("DELETE", "/v1/auth/me", None, None),
             ("POST", "/v1/auth/google", {}, None), ("GET", "/v1/auth/.well-known/jwks.json", None, None),
             ("POST", "/v1/auth/logout", {"refresh_token": t["refresh_token"]}, None)]
    for m, p, b, tok in cases:
        r = call(system, m, p, b, token=tok)
        assert r.headers["Cache-Control"] == "no-store", (m, p)
        if r.status >= 400:
            e = r.body["error"]
            assert set(e) >= {"code", "message"} and any("а" <= ch.lower() <= "я" for ch in e["message"])


def test_404_and_405(system):
    r = call(system, "GET", "/v1/unknown")
    assert r.status == 404 and r.body["error"]["code"] == "not_found"
    r = call(system, "GET", "/v1/auth/google")
    assert r.status == 405 and "Allow" in r.headers
    assert call(system, "OPTIONS", "/v1/sync/items").status == 405  # CORS выключен: preflight не обслуживаем


def test_auth_body_limited_to_8kb(system):
    big = b'{"id_token":"' + b"a" * 9000 + b'"}'
    r = call(system, "POST", "/v1/auth/google", raw=big)
    assert r.status == 413 and r.body["error"]["code"] == "payload_too_large"


def test_health_ok_and_db_down_gives_500():
    s = build_system()
    assert call(s, "GET", "/v1/auth/health").body == {"status": "ok"}

    class Down(MemoryStore):
        def ping(self):
            raise RuntimeError("db is down")

    s2 = build_system(store=Down())
    assert call(s2, "GET", "/v1/auth/health").status == 500


# ---------- секреты не попадают в логи и ответы ----------
def test_unexpected_error_is_500_and_leaks_nothing(system):
    t = login(system)
    secret = "SECRET-TOKEN-do-not-log-123"
    records = []

    class H(logging.Handler):
        def emit(self, rec):
            records.append(rec.getMessage() + (str(rec.exc_info) if rec.exc_info else ""))

    h = H()
    logging.getLogger("dkauth").addHandler(h)
    try:
        def boom(*a, **k):
            raise RuntimeError(secret)

        system.store.status = boom
        r = call(system, "GET", "/v1/sync/status", token=t["access_token"])
    finally:
        logging.getLogger("dkauth").removeHandler(h)
    assert r.status == 500 and r.body["error"]["code"] == "internal"
    assert secret not in repr(r.body)
    assert records and all(secret not in x and t["access_token"] not in x for x in records)
    assert "RuntimeError" in records[0]


def test_safe_exc_summary_has_no_message():
    try:
        raise ValueError("password=hunter2")
    except ValueError as e:
        out = safe_exc_summary(e)
    assert "hunter2" not in out and out.startswith("ValueError")


def test_response_sub_hash_is_short_and_not_the_sub(system):
    t = login(system)
    r = call(system, "GET", "/v1/auth/me", token=t["access_token"])
    assert r.sub_hash and len(r.sub_hash) == 8 and r.sub_hash not in t["user"]["id"]


# ---------- конфигурация ----------
GOOD = {"APP_ENV": "prod", "DB_HOST": "127.0.0.1", "DB_NAME": "darkknight", "DB_USER": "dkauth",
        "DB_PASSWORD": "pw", "JWT_PRIVATE_KEY_PATH": "/etc/darkknight/jwt_private.pem", "JWT_KID": "dk-1",
        "GOOGLE_CLIENT_IDS": "a.apps.googleusercontent.com, b.apps.googleusercontent.com"}


def test_config_defaults():
    c = Config.from_env(GOOD)
    assert c.db_port == 3306 and c.sync_kinds == ("analysis",) and not c.is_dev
    assert c.google_client_ids == ("a.apps.googleusercontent.com", "b.apps.googleusercontent.com")
    assert (c.max_payload_bytes, c.max_items_per_request, c.max_body_bytes) == (262144, 50, 1048576)
    assert (c.max_user_items, c.max_user_bytes, c.access_ttl_seconds, c.refresh_ttl_days) == (1000, 20971520, 900, 60)


def test_config_names_every_missing_variable():
    for name in ("APP_ENV", "DB_HOST", "DB_NAME", "DB_USER", "DB_PASSWORD", "JWT_PRIVATE_KEY_PATH", "JWT_KID",
                 "GOOGLE_CLIENT_IDS"):
        env = {k: v for k, v in GOOD.items() if k != name}
        with pytest.raises(ConfigError) as ei:
            Config.from_env(env)
        assert name in str(ei.value)
    with pytest.raises(ConfigError) as ei:
        Config.from_env({})
    assert all(n in str(ei.value) for n in GOOD)  # все сразу, а не по одной


def test_config_validation_of_values():
    for bad in ({"APP_ENV": "staging"}, {"DB_PORT": "abc"}, {"SYNC_MAX_ITEMS_PER_REQUEST": "0"},
                {"SYNC_KINDS": "Bad Kind"}, {"RATE_IP_PER_MIN": "-5"}, {"GOOGLE_CLIENT_IDS": " , "}):
        with pytest.raises(ConfigError):
            Config.from_env({**GOOD, **bad})
    c = Config.from_env({**GOOD, "SYNC_KINDS": "analysis,notes", "SYNC_MAX_USER_ITEMS": "5", "APP_ENV": "dev"})
    assert c.sync_kinds == ("analysis", "notes") and c.max_user_items == 5 and c.is_dev
