import json

import pytest

from conftest import T0, build_system, call, item, login, put_items

ISO = "%Y-%m-%dT%H:%M:%SZ"


def err(r):
    return r.body["error"]


def get(system, token, kind="analysis", **q):
    query = {"kind": kind}
    query.update({k: str(v) for k, v in q.items()})
    return call(system, "GET", "/v1/sync/items", token=token, query=query)


@pytest.fixture
def tok(system):
    return login(system)["access_token"]


def test_put_then_get_roundtrip(system, tok):
    r = put_items(system, tok, [item("game:1", {"acc": 91.5, "moves": [1, 2], "名前": "значение"})])
    assert r.status == 200 and r.body == {"accepted": 1, "skipped": 0, "rev": 1}
    g = get(system, tok)
    assert g.status == 200
    assert g.body == {"items": [{"key": "game:1", "payload": {"acc": 91.5, "moves": [1, 2], "名前": "значение"},
                                 "rev": 1}], "next_after": 1, "has_more": False}


def test_payload_stored_as_canonical_json_text(system, tok):
    put_items(system, tok, [item("k", {"b": 1, "a": {"d": 2, "c": 3}})])
    stored = next(iter(system.store.items.values()))["payload"]
    assert stored == '{"a":{"c":3,"d":2},"b":1}'


def test_pagination_by_rev(system, tok):
    put_items(system, tok, [item(f"g{i}") for i in range(5)])
    p1 = get(system, tok, limit=2).body
    assert [i["rev"] for i in p1["items"]] == [1, 2] and p1["has_more"] and p1["next_after"] == 2
    p2 = get(system, tok, limit=2, after=p1["next_after"]).body
    assert [i["rev"] for i in p2["items"]] == [3, 4] and p2["has_more"]
    p3 = get(system, tok, limit=2, after=p2["next_after"]).body
    assert [i["rev"] for i in p3["items"]] == [5] and not p3["has_more"] and p3["next_after"] == 5
    p4 = get(system, tok, limit=2, after=5).body
    assert p4 == {"items": [], "next_after": 5, "has_more": False}


def test_default_limit_is_100_and_max_200(system, tok):
    for chunk in range(3):
        put_items(system, tok, [item(f"g{chunk}-{i}") for i in range(50)])
    assert len(get(system, tok).body["items"]) == 100
    assert get(system, tok, limit=200).body["has_more"] is False
    assert get(system, tok, limit=201).status == 422


def test_updating_item_gets_new_rev_and_reappears(system, tok):
    put_items(system, tok, [item("a"), item("b")])
    r = put_items(system, tok, [item("a", {"v": 2})])
    assert r.body == {"accepted": 1, "skipped": 0, "rev": 3}
    page = get(system, tok, after=2).body["items"]
    assert [(i["key"], i["rev"], i["payload"]) for i in page] == [("a", 3, {"v": 2})]
    assert len(get(system, tok).body["items"]) == 2  # запись заменена, а не добавлена


def test_upsert_respects_client_updated_at(system, tok):
    put_items(system, tok, [item("a", {"v": 1}, "2026-05-01T10:00:00Z")])
    older = put_items(system, tok, [item("a", {"v": 0}, "2026-05-01T09:59:59Z")])
    assert older.body == {"accepted": 0, "skipped": 1, "rev": 1}
    assert get(system, tok).body["items"][0]["payload"] == {"v": 1}
    same = put_items(system, tok, [item("a", {"v": 2}, "2026-05-01T10:00:00Z")])  # не старше: принимаем
    assert same.body["accepted"] == 1
    newer = put_items(system, tok, [item("a", {"v": 3}, "2026-05-02T10:00:00+00:00")])
    assert newer.body["accepted"] == 1
    assert get(system, tok).body["items"][0]["payload"] == {"v": 3}


def test_missing_client_updated_at_on_either_side_always_accepts(system, tok):
    put_items(system, tok, [item("a", {"v": 1}, "2026-05-01T10:00:00Z")])
    assert put_items(system, tok, [item("a", {"v": 2})]).body["accepted"] == 1  # у новой нет
    assert put_items(system, tok, [item("a", {"v": 3}, "2026-01-01T00:00:00Z")]).body["accepted"] == 1  # у сохранённой нет


def test_offsets_are_converted_to_utc(system, tok):
    put_items(system, tok, [item("a", {"v": 1}, "2026-05-01T12:00:00+02:00")])  # = 10:00 UTC
    r = put_items(system, tok, [item("a", {"v": 0}, "2026-05-01T09:30:00Z")])
    assert r.body["skipped"] == 1


def test_far_future_client_updated_at_is_clamped_to_now(system, tok):
    put_items(system, tok, [item("a", {"v": 1}, "2099-01-01T00:00:00Z")])
    saved = next(iter(system.store.items.values()))["cua"]
    assert saved is not None and saved.year == 2027  # T0 = 2027-01-15: поправлено до «сейчас», а не 2099
    # поэтому честная запись с настоящим временем потом не блокируется «будущим» штампом
    ok = put_items(system, tok, [item("a", {"v": 2}, "2027-01-15T08:00:00Z")])
    assert ok.body["accepted"] == 1 and system.clock() == T0


def test_bad_client_updated_at(system, tok):
    for bad in ("yesterday", 123, "1999-01-01T00:00:00Z", "x" * 50):
        r = put_items(system, tok, [item("a", cua=None) | {"client_updated_at": bad}])
        assert r.status == 422 and err(r)["field"] == "items[0].client_updated_at", bad


def test_rev_is_monotonic_across_requests(system, tok):
    revs = []
    for i in range(4):
        revs.append(put_items(system, tok, [item(f"k{i}a"), item(f"k{i}b")]).body["rev"])
    assert revs == [2, 4, 6, 8]


def test_each_user_sees_only_own_items(system):
    a = login(system, "g-a", "a@example.com")["access_token"]
    b = login(system, "g-b", "b@example.com")["access_token"]
    put_items(system, a, [item("shared-key", {"owner": "a"})])
    assert get(system, b).body["items"] == []
    put_items(system, b, [item("shared-key", {"owner": "b"})])
    assert get(system, a).body["items"][0]["payload"] == {"owner": "a"}
    assert get(system, b).body["items"][0]["payload"] == {"owner": "b"}
    assert call(system, "GET", "/v1/sync/status", token=a).body["items"] == 1


def test_user_id_in_body_or_query_is_ignored(system):
    a = login(system, "g-a", "a@example.com")
    b = login(system, "g-b", "b@example.com")
    put_items(system, a["access_token"], [item("k", {"owner": "a"})])
    r = call(system, "PUT", "/v1/sync/items", {"kind": "analysis", "user_id": a["user"]["id"],
                                               "items": [item("k2", {"owner": "b"})]}, token=b["access_token"])
    assert r.status == 200
    g = call(system, "GET", "/v1/sync/items", token=b["access_token"],
             query={"kind": "analysis", "user_id": a["user"]["id"]})
    assert [i["key"] for i in g.body["items"]] == ["k2"]


# ---------- лимиты ----------
def test_payload_too_large(system, tok):
    big = {"x": "a" * (256 * 1024)}
    r = put_items(system, tok, [item("a", big)])
    assert r.status == 413 and err(r)["code"] == "payload_too_large"
    ok = put_items(system, tok, [item("a", {"x": "a" * (256 * 1024 - 20)})])
    assert ok.status == 200


def test_too_many_items_in_request(system, tok):
    r = put_items(system, tok, [item(f"k{i}") for i in range(51)])
    assert r.status == 413 and err(r)["code"] == "payload_too_large"
    assert put_items(system, tok, [item(f"k{i}") for i in range(50)]).status == 200


def test_request_body_over_1mb(system, tok):
    raw = b'{"kind":"analysis","items":[],"pad":"' + b"a" * (1024 * 1024) + b'"}'
    r = call(system, "PUT", "/v1/sync/items", raw=raw, token=tok)
    assert r.status == 413 and err(r)["code"] == "payload_too_large"


def test_quota_on_item_count_and_atomicity():
    s = build_system(max_user_items=3)
    tok = login(s)["access_token"]
    assert put_items(s, tok, [item("a"), item("b")]).status == 200
    r = put_items(s, tok, [item("c"), item("d")])  # вышло бы 4
    assert r.status == 413 and err(r)["code"] == "quota_exceeded" and "3" in err(r)["message"]
    assert call(s, "GET", "/v1/sync/status", token=tok).body["items"] == 2  # ничего не записано частично
    assert put_items(s, tok, [item("a", {"v": 2}), item("c")]).status == 200  # замена не считается новой записью
    assert put_items(s, tok, [item("a", {"v": 3})]).status == 200  # на лимите, но замена разрешена


def test_quota_on_total_bytes():
    s = build_system(max_user_bytes=1000)
    tok = login(s)["access_token"]
    assert put_items(s, tok, [item("a", {"x": "a" * 400})]).status == 200
    r = put_items(s, tok, [item("b", {"x": "b" * 400}), item("c", {"x": "c" * 400})])
    assert r.status == 413 and err(r)["code"] == "quota_exceeded"
    assert put_items(s, tok, [item("a", {"x": "z" * 100})]).status == 200  # уменьшение места разрешено
    assert call(s, "GET", "/v1/sync/status", token=tok).body["bytes"] < 200


def test_status(system, tok):
    put_items(system, tok, [item("a", {"x": "é"})])
    r = call(system, "GET", "/v1/sync/status", token=tok)
    assert r.body == {"items": 1, "bytes": len('{"x":"é"}'.encode("utf-8")), "limit_items": 1000,
                      "limit_bytes": 20 * 1024 * 1024}


# ---------- валидация ----------
def test_unknown_or_missing_kind(system, tok):
    r = put_items(system, tok, [item("a")], kind="secrets")
    assert r.status == 422 and err(r)["field"] == "kind"
    assert call(system, "GET", "/v1/sync/items", token=tok, query={"kind": "other"}).status == 422
    assert call(system, "GET", "/v1/sync/items", token=tok).status == 422
    assert call(system, "PUT", "/v1/sync/items", {"items": []}, token=tok).status == 422


def test_new_kind_is_just_config():
    s = build_system(sync_kinds=("analysis", "notes"))
    tok = login(s)["access_token"]
    assert put_items(s, tok, [item("n1")], kind="notes").status == 200
    assert get(s, tok, kind="notes").body["items"][0]["key"] == "n1"
    assert get(s, tok, kind="analysis").body["items"] == []


def test_item_key_rules(system, tok):
    long = "k" * 256
    for bad in ("", long, "a\nb", "a\x00b", "a\x7fb", " lead", "trail ", "\t", 5, None):
        r = put_items(system, tok, [{"key": bad, "payload": {}}])
        assert r.status == 422 and err(r)["field"] == "items[0].key", repr(bad)
    for good in ("k" * 255, "https://chess.com/game/live/123", "партия-№1", "a b"):
        assert put_items(system, tok, [item(good)]).status == 200, good


def test_duplicate_keys_in_one_request(system, tok):
    r = put_items(system, tok, [item("a"), item("b"), item("a")])
    assert r.status == 422 and err(r)["field"] == "items[2].key"


def test_payload_must_be_json_object(system, tok):
    for bad in ([1, 2], "text", 5, None, True):
        r = put_items(system, tok, [{"key": "a", "payload": bad}])
        assert r.status == 422 and err(r)["field"] == "items[0].payload", repr(bad)
    r = put_items(system, tok, [{"key": "a"}])
    assert r.status == 422


def test_nan_and_garbage_bodies_rejected(system, tok):
    r = call(system, "PUT", "/v1/sync/items", raw=b'{"kind":"analysis","items":[{"key":"a","payload":{"x":NaN}}]}', token=tok)
    assert r.status == 422 and err(r)["field"] == "body"
    r = call(system, "PUT", "/v1/sync/items", raw=b"\xff\xfe", token=tok)
    assert r.status == 422
    r = call(system, "PUT", "/v1/sync/items", raw=b"[" * 100000 + b"]" * 100000, token=tok)
    assert r.status == 422
    r = put_items(system, tok, "not-a-list")
    assert r.status == 422
    r = call(system, "PUT", "/v1/sync/items", {"kind": "analysis", "items": ["str"]}, token=tok)
    assert r.status == 422 and err(r)["field"] == "items[0]"
    r = call(system, "PUT", "/v1/sync/items", raw=b'{"kind":"analysis","items":[{"key":"a\\ud800","payload":{}}]}', token=tok)
    assert r.status == 422  # одинокий суррогат нельзя сохранить в utf-8


def test_empty_items_list_is_ok(system, tok):
    r = put_items(system, tok, [])
    assert r.status == 200 and r.body == {"accepted": 0, "skipped": 0, "rev": 0}


def test_query_params_validation(system, tok):
    for q in ({"after": "-1"}, {"after": "abc"}, {"limit": "0"}, {"limit": "1.5"}, {"after": "9" * 25}):
        r = call(system, "GET", "/v1/sync/items", token=tok, query={"kind": "analysis", **q})
        assert r.status == 422, q


# ---------- доступ ----------
def test_sync_requires_valid_access_token(system, clock):
    t = login(system)
    r = call(system, "GET", "/v1/sync/status")
    assert r.status == 401 and err(r)["code"] == "unauthorized"
    assert call(system, "GET", "/v1/sync/status", token="junk").status == 401
    foreign = login(build_system())["access_token"]
    r = call(system, "GET", "/v1/sync/status", token=foreign)
    assert r.status == 401 and err(r)["code"] == "unauthorized"
    clock.t += 1000
    r = call(system, "PUT", "/v1/sync/items", {"kind": "analysis", "items": []}, token=t["access_token"])
    assert r.status == 401 and err(r)["code"] == "unauthorized"


def test_sync_rejects_alg_none_token(system):
    import jwt

    login(system)
    tok = jwt.encode({"iss": "darkknight-auth", "aud": "darkknight-api", "sub": "11111111-1111-4111-8111-111111111111",
                      "email": "a@b.c", "iat": int(T0), "exp": int(T0) + 900}, None, algorithm="none",
                     headers={"kid": "test-kid"})
    assert call(system, "GET", "/v1/sync/status", token=tok).status == 401


def test_per_user_rate_limit_returns_429_with_retry_after():
    s = build_system(rate_sub_per_min=3)
    tok = login(s)["access_token"]
    for _ in range(3):
        assert call(s, "GET", "/v1/sync/status", token=tok).status == 200
    r = call(s, "GET", "/v1/sync/status", token=tok)
    assert r.status == 429 and err(r)["code"] == "rate_limited"
    assert r.headers["Retry-After"] == str(err(r)["retry_after"]) and err(r)["retry_after"] >= 1
    s.clock.t += 61
    assert call(s, "GET", "/v1/sync/status", token=tok).status == 200
