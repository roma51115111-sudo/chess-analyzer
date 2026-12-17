import pytest

from auth.accounts import to_utc_naive
from auth.verify_access_token import verify_access_token
from conftest import T0, add_unverified_user, build_system, call, item, login, put_items, run_threads


def err(resp):
    return resp.body["error"]


# ---------- вход через Google ----------
def test_new_user_gets_tokens_and_hashed_refresh(system):
    t = login(system, "g1", "New.User@Example.COM")
    assert set(t) == {"access_token", "refresh_token", "expires_in", "user"}
    assert t["expires_in"] == 900
    assert t["user"]["email"] == "new.user@example.com"  # почта в нижнем регистре
    claims = verify_access_token(t["access_token"], system.signer.keys, now=T0)
    assert claims.sub == t["user"]["id"] and claims.email == "new.user@example.com"
    stored = list(system.store.refresh)
    assert len(stored) == 1 and t["refresh_token"] not in stored  # в БД только хэш
    u = system.store.get_user(t["user"]["id"])
    assert u.email_verified_at is not None


def test_repeat_login_same_user_new_chain(system):
    a = login(system, "g1", "u@example.com")
    b = login(system, "g1", "u@example.com")
    assert a["user"]["id"] == b["user"]["id"]
    assert a["refresh_token"] != b["refresh_token"]
    assert len({v["family"] for v in system.store.refresh.values()}) == 2
    assert len(system.store.users) == 1


def test_links_to_existing_verified_user_with_same_email(system):
    a = login(system, "g-old", "same@example.com")
    b = login(system, "g-new", "SAME@example.com")  # другой sub, та же подтверждённая почта
    assert a["user"]["id"] == b["user"]["id"]
    r = call(system, "GET", "/v1/auth/me", token=b["access_token"])
    assert r.status == 200 and r.body["providers"] == ["google"]
    assert len(system.store.identities) == 2


def test_unverified_user_is_replaced_not_linked(system):
    old = add_unverified_user(system.store, "victim@example.com", to_utc_naive(T0))
    system.store.put_items(old, "analysis", [], to_utc_naive(T0), __import__("auth.store", fromlist=["SyncLimits"]).SyncLimits(10, 10**6))
    t = login(system, "g-real", "victim@example.com")
    assert t["user"]["id"] != old  # захват аккаунта предварительной регистрацией невозможен
    assert system.store.get_user(old) is None
    assert len(system.store.users) == 1


def test_google_errors(system):
    system.google.fail("bad-aud-token-0001", "aud")
    r = call(system, "POST", "/v1/auth/google", {"id_token": "bad-aud-token-0001"})
    assert r.status == 401 and err(r)["code"] == "google_failed"
    r = call(system, "POST", "/v1/auth/google", {"id_token": "never-registered-token"})
    assert r.status == 401 and err(r)["code"] == "google_failed"
    system.google.fail("jwks-down-token-01", "jwks_unavailable", unavailable=True)
    r = call(system, "POST", "/v1/auth/google", {"id_token": "jwks-down-token-01"})
    assert r.status == 500 and err(r)["code"] == "internal"
    assert not system.store.users


def test_google_request_validation(system):
    for body in ({}, {"id_token": 5}, {"id_token": ""}, {"id_token": "x" * 5000}):
        r = call(system, "POST", "/v1/auth/google", body)
        assert r.status == 422 and err(r)["code"] == "validation_error" and err(r)["field"] == "id_token"
    r = call(system, "POST", "/v1/auth/google", raw=b"not json")
    assert r.status == 422 and err(r)["field"] == "body"
    r = call(system, "POST", "/v1/auth/google", raw=b"[1,2]")
    assert r.status == 422


def test_bad_google_email_rejected(system):
    tok = system.google.add("weird-email-token-1", "g-w", "no-at-sign")
    r = call(system, "POST", "/v1/auth/google", {"id_token": tok})
    assert r.status == 401 and err(r)["code"] == "google_failed"


# ---------- refresh ----------
def test_refresh_rotates_token(system):
    t = login(system)
    r = call(system, "POST", "/v1/auth/refresh", {"refresh_token": t["refresh_token"]})
    assert r.status == 200
    assert r.body["refresh_token"] != t["refresh_token"] and r.body["user"] == t["user"]
    assert verify_access_token(r.body["access_token"], system.signer.keys, now=T0).sub == t["user"]["id"]
    again = call(system, "POST", "/v1/auth/refresh", {"refresh_token": r.body["refresh_token"]})
    assert again.status == 200  # новый токен работает


def test_reuse_of_old_refresh_kills_whole_chain(system):
    t = login(system)
    r1 = call(system, "POST", "/v1/auth/refresh", {"refresh_token": t["refresh_token"]})
    r2 = call(system, "POST", "/v1/auth/refresh", {"refresh_token": r1.body["refresh_token"]})
    assert r2.status == 200
    reuse = call(system, "POST", "/v1/auth/refresh", {"refresh_token": t["refresh_token"]})  # старый токен
    assert reuse.status == 401 and err(reuse)["code"] == "invalid_token"
    for tok in (r1.body["refresh_token"], r2.body["refresh_token"]):  # вся цепочка погашена
        x = call(system, "POST", "/v1/auth/refresh", {"refresh_token": tok})
        assert x.status == 401 and err(x)["code"] == "invalid_token"


def test_other_chain_survives_reuse_attack(system):
    a = login(system)
    b = login(system)  # второе устройство, другая цепочка
    call(system, "POST", "/v1/auth/refresh", {"refresh_token": a["refresh_token"]})
    call(system, "POST", "/v1/auth/refresh", {"refresh_token": a["refresh_token"]})  # повтор: цепочка A мертва
    ok = call(system, "POST", "/v1/auth/refresh", {"refresh_token": b["refresh_token"]})
    assert ok.status == 200


def test_unknown_and_expired_refresh(system, clock):
    r = call(system, "POST", "/v1/auth/refresh", {"refresh_token": "x" * 43})
    assert r.status == 401 and err(r)["code"] == "invalid_token"
    t = login(system)
    clock.t += 60 * 86400 + 1
    r = call(system, "POST", "/v1/auth/refresh", {"refresh_token": t["refresh_token"]})
    assert r.status == 401 and err(r)["code"] == "invalid_token"


def test_parallel_refresh_only_one_wins(system):
    t = login(system)
    res = run_threads(8, lambda i: call(system, "POST", "/v1/auth/refresh", {"refresh_token": t["refresh_token"]},
                                        ip=f"198.51.100.{i + 1}"))
    codes = sorted(r.status for r in res)
    assert codes == [200] + [401] * 7
    winner = next(r for r in res if r.status == 200)
    # повторное предъявление погасило цепочку, поэтому токен победителя тоже мёртв
    x = call(system, "POST", "/v1/auth/refresh", {"refresh_token": winner.body["refresh_token"]})
    assert x.status == 401


# ---------- logout ----------
def test_logout_kills_chain_and_is_idempotent(system):
    t = login(system)
    r1 = call(system, "POST", "/v1/auth/refresh", {"refresh_token": t["refresh_token"]})
    out = call(system, "POST", "/v1/auth/logout", {"refresh_token": r1.body["refresh_token"]})
    assert out.status == 204 and out.body is None and out.encode() == b""
    x = call(system, "POST", "/v1/auth/refresh", {"refresh_token": r1.body["refresh_token"]})
    assert x.status == 401
    again = call(system, "POST", "/v1/auth/logout", {"refresh_token": "u" * 43})
    assert again.status == 204  # неизвестный токен: тоже 204, ничего не выдаём


# ---------- /me и проверка access-токена ----------
def test_me(system):
    t = login(system, "g1", "me@example.com")
    r = call(system, "GET", "/v1/auth/me", token=t["access_token"])
    assert r.status == 200 and r.body == {"id": t["user"]["id"], "email": "me@example.com", "providers": ["google"],
                                          "links": [], "required": "any", "ready": False, "plan": "free"}


def test_access_token_failures(system, clock):
    t = login(system)
    r = call(system, "GET", "/v1/auth/me")
    assert r.status == 401 and err(r)["code"] == "unauthorized"
    r = call(system, "GET", "/v1/auth/me", headers={"authorization": "Basic abc"})
    assert r.status == 401 and err(r)["code"] == "unauthorized"
    r = call(system, "GET", "/v1/auth/me", token="garbage")
    assert r.status == 401 and err(r)["code"] == "unauthorized"
    other = build_system()  # токен, подписанный чужим ключом
    t2 = login(other)
    r = call(system, "GET", "/v1/auth/me", token=t2["access_token"])
    assert r.status == 401 and err(r)["code"] == "unauthorized"
    clock.t += 901 + 10
    r = call(system, "GET", "/v1/auth/me", token=t["access_token"])
    assert r.status == 401 and err(r)["code"] == "unauthorized"


def test_jwks_endpoint(system):
    r = call(system, "GET", "/v1/auth/.well-known/jwks.json")
    assert r.status == 200 and r.body["keys"][0]["kid"] == "test-kid" and r.body["keys"][0]["kty"] == "OKP"


# ---------- удаление аккаунта ----------
def test_delete_account_cascades(system):
    t = login(system, "g1", "del@example.com")
    assert put_items(system, t["access_token"], [item("a"), item("b")]).status == 200
    tok = system.google.add("fresh-google-token1", "g1", "del@example.com")
    r = call(system, "POST", "/v1/auth/account/delete", {"id_token": tok}, token=t["access_token"])
    assert r.status == 204
    assert system.store.get_user(t["user"]["id"]) is None
    assert not system.store.items and not system.store.refresh and not system.store.identities
    x = call(system, "GET", "/v1/auth/me", token=t["access_token"])
    assert x.status == 401 and err(x)["code"] == "unauthorized"
    x = call(system, "POST", "/v1/auth/refresh", {"refresh_token": t["refresh_token"]})
    assert x.status == 401 and err(x)["code"] == "invalid_token"


def test_delete_with_foreign_id_token_rejected(system):
    a = login(system, "g-a", "a@example.com")
    login(system, "g-b", "b@example.com")
    put_items(system, a["access_token"], [item("a")])
    foreign = system.google.add("b-google-token-0001", "g-b", "b@example.com")
    r = call(system, "POST", "/v1/auth/account/delete", {"id_token": foreign}, token=a["access_token"])
    assert r.status == 401 and err(r)["code"] == "google_failed"
    assert system.store.get_user(a["user"]["id"]) is not None and system.store.items
    assert len(system.store.users) == 2


def test_delete_requires_fresh_google_token(system, clock):
    a = login(system, "g-a", "a@example.com")
    old = system.google.add("old-google-token-001", "g-a", "a@example.com", iat=clock() - 3600)
    r = call(system, "POST", "/v1/auth/account/delete", {"id_token": old}, token=a["access_token"])
    assert r.status == 401 and err(r)["code"] == "google_failed"
    assert system.store.get_user(a["user"]["id"]) is not None


def test_delete_requires_access_token_and_valid_body(system):
    a = login(system)
    r = call(system, "POST", "/v1/auth/account/delete", {"id_token": "whatever-token"})
    assert r.status == 401 and err(r)["code"] == "unauthorized"
    r = call(system, "POST", "/v1/auth/account/delete", {}, token=a["access_token"])
    assert r.status == 422


def test_user_deleted_after_token_issued_gives_401_not_500(system):
    t = login(system)
    system.store.delete_user(t["user"]["id"])
    for method, path, body, query in [("GET", "/v1/auth/me", None, None),
                                       ("GET", "/v1/sync/status", None, None),
                                       ("GET", "/v1/sync/items", None, {"kind": "analysis"}),
                                       ("PUT", "/v1/sync/items", {"kind": "analysis", "items": [item("a")]}, None)]:
        r = call(system, method, path, body, token=t["access_token"], query=query)
        assert r.status == 401 and err(r)["code"] == "unauthorized", path


def test_user_vanishing_during_put_gives_401(system):
    """Пользователь удалён между проверкой токена и записью: store бросает UserGone -> 401."""
    t = login(system)
    real = system.store.put_items

    def vanish(user_id, *a, **k):
        system.store.delete_user(user_id)
        return real(user_id, *a, **k)

    system.store.put_items = vanish
    r = put_items(system, t["access_token"], [item("a")])
    assert r.status == 401 and err(r)["code"] == "unauthorized"
