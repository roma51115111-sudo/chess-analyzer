"""Проверки оболочки FastAPI. Нужны fastapi и httpx (есть в requirements.txt); без них модуль пропускается."""
import json

import pytest

pytest.importorskip("fastapi")
pytest.importorskip("httpx")

from fastapi.testclient import TestClient  # noqa: E402

from auth.app import create_app  # noqa: E402
from conftest import build_system, item, login  # noqa: E402


def make_client(**cfg):
    s = build_system(**cfg)
    return s, TestClient(create_app(api=s.api))


def auth(t):
    return {"Authorization": f"Bearer {t['access_token']}"}


def test_end_to_end_flow_and_headers():
    s, c = make_client()
    tok = s.google.add("google-id-token-0001", "g1", "u@example.com")
    r = c.post("/v1/auth/google", json={"id_token": tok})
    assert r.status_code == 200 and r.headers["cache-control"] == "no-store"
    assert r.headers["content-type"].startswith("application/json")
    t = r.json()
    me = c.get("/v1/auth/me", headers=auth(t))
    assert me.status_code == 200 and me.json()["email"] == "u@example.com"
    put = c.put("/v1/sync/items", headers=auth(t), json={"kind": "analysis", "items": [item("a", {"x": "значение"})]})
    assert put.status_code == 200 and put.json()["accepted"] == 1
    got = c.get("/v1/sync/items", headers=auth(t), params={"kind": "analysis"})
    assert got.json()["items"][0]["payload"] == {"x": "значение"}


def test_no_store_on_every_kind_of_response():
    s, c = make_client()
    t = login(s)
    for r in (c.get("/v1/auth/me", headers=auth(t)), c.get("/v1/auth/me"), c.get("/v1/unknown"),
              c.post("/v1/auth/google", content=b"not json"), c.get("/v1/auth/.well-known/jwks.json"),
              c.post("/v1/auth/logout", json={"refresh_token": t["refresh_token"]})):
        assert r.headers["cache-control"] == "no-store"


def test_logout_204_has_empty_body():
    s, c = make_client()
    t = login(s)
    r = c.post("/v1/auth/logout", json={"refresh_token": t["refresh_token"]})
    assert r.status_code == 204 and r.content == b""


def test_cors_is_off_and_docs_are_hidden():
    s, c = make_client()
    r = c.options("/v1/sync/items", headers={"Origin": "https://evil.example",
                                             "Access-Control-Request-Method": "PUT"})
    assert r.status_code == 405 and "access-control-allow-origin" not in r.headers
    r = c.get("/v1/auth/.well-known/jwks.json", headers={"Origin": "https://evil.example"})
    assert "access-control-allow-origin" not in r.headers
    for path in ("/docs", "/redoc", "/openapi.json"):
        assert c.get(path).status_code == 404


def test_body_size_limits_by_content_length():
    s, c = make_client()
    t = login(s)
    r = c.post("/v1/auth/google", content=b'{"id_token":"' + b"a" * 9000 + b'"}')
    assert r.status_code == 413 and r.json()["error"]["code"] == "payload_too_large"
    r = c.put("/v1/sync/items", headers=auth(t), content=b"x" * (1024 * 1024 + 1))
    assert r.status_code == 413


def test_x_forwarded_for_from_untrusted_peer_cannot_dodge_rate_limit():
    s, c = make_client(rate_auth_ip_per_min=3)
    codes = [c.post("/v1/auth/refresh", json={"refresh_token": "x" * 43},
                    headers={"X-Forwarded-For": f"10.0.0.{i}"}).status_code for i in range(5)]
    assert codes == [401, 401, 401, 429, 429]


def test_429_has_retry_after_header_and_json():
    s, c = make_client(rate_auth_ip_per_min=1)
    c.post("/v1/auth/refresh", json={"refresh_token": "x" * 43})
    r = c.post("/v1/auth/refresh", json={"refresh_token": "x" * 43})
    assert r.status_code == 429 and int(r.headers["retry-after"]) >= 1
    assert r.json()["error"]["code"] == "rate_limited" and r.json()["error"]["retry_after"] >= 1
