import logging

import pytest

from auth.config import Config, ConfigError
from auth.links import CODE_ALPHABET, HttpError, HttpResponse
from conftest import build_system, call, login, run_threads

PLAYER = "https://api.chess.com/pub/player/"
ACCOUNT = "https://lichess.org/api/account"
TOKEN = "https://lichess.org/api/token"
LI_TOKEN = "lio_SECRETtoken123456"


def post(s, tok, path, body):
    return call(s, "POST", "/v1/auth/links/" + path, body, token=tok)


def me(s, tok):
    return call(s, "GET", "/v1/auth/me", token=tok).body


def user(s, n=1):
    return login(s, f"g{n}", f"u{n}@example.com", ip=f"198.51.100.{n}")["access_token"]


def code_of(r):
    return r.status, r.body["error"]["code"]


def challenge(s, tok, nick="magnus"):
    r = post(s, tok, "chesscom/challenge", {"username": nick})
    assert r.status == 200, r.body
    return r.body["code"]


def verify(s, tok, nick="magnus"):
    return post(s, tok, "chesscom/verify", {"username": nick})


def link_chesscom(s, tok, nick="magnus", pid=42):
    s.http.player(nick, pid)
    s.http.player(nick, pid, challenge(s, tok, nick))
    return verify(s, tok, nick)


def link_lichess(s, tok, uid="drnick", li_token=LI_TOKEN):
    s.http.lichess(li_token, uid, uid.title())
    return post(s, tok, "lichess", {"access_token": li_token})


@pytest.fixture
def s(clock):
    # лимиты на пользователя проверяются отдельно
    return build_system(clock=clock, rate_link_challenge_per_min=100, rate_link_verify_per_min=100)


# ---------- chess.com ----------
def test_challenge_and_verify(s):
    a = user(s)
    s.http.player("magnus", 42)
    r = post(s, a, "chesscom/challenge", {"username": "  MagNus "})
    code = r.body["code"]
    assert r.body["expires_in"] == 1800
    assert code.startswith("dk-") and len(code) == 9 and set(code[3:]) <= set(CODE_ALPHABET)
    assert not set("0O1IL") & set(CODE_ALPHABET)
    s.http.player("magnus", 42, f"Oslo, {code.upper()} !")  # регистр и лишний текст не мешают
    r = verify(s, a, "MAGNUS")
    assert r.status == 200 and r.body["ready"] is True and r.body["plan"] == "free"
    assert r.body["links"][0]["provider"] == "chesscom" and r.body["links"][0]["username"] == "magnus"
    assert r.body["links"][0]["verified_at"].endswith("Z") and r.body["providers"] == ["google"]
    assert s.store.list_links(r.body["id"])[0].provider_uid == "42"
    assert s.http.calls[-1][2]["User-Agent"] == "DarkKnight/1.0 (darknightchess2026@gmail.com)"


def test_repeat_verify_is_idempotent_without_new_request(s):
    a = user(s)
    assert link_chesscom(s, a).status == 200
    n = len(s.http.calls)
    assert verify(s, a).status == 200 and len(s.http.calls) == n
    challenge(s, a)  # и с новым кодом для того же аккаунта
    s.http.player("magnus", 42, s.store.get_challenge(me(s, a)["id"], "chesscom").code)
    assert verify(s, a).status == 200


def test_expired_code(s, clock):
    a = user(s)
    s.http.player("magnus", 42)
    s.http.player("magnus", 42, challenge(s, a))
    clock.t += 1800
    a = user(s)  # access-токен тоже истёк
    assert code_of(verify(s, a)) == (422, "code_not_found")


def test_missing_wrong_replaced_and_foreign_code(s):
    a, b = user(s, 1), user(s, 2)
    s.http.player("magnus", 42)
    assert code_of(verify(s, a)) == (422, "code_not_found")  # challenge не было
    old = challenge(s, a)
    new = challenge(s, a)
    other = challenge(s, b)
    for location in (None, "", "dk-ZZZZZZ", old, other):
        s.http.player("magnus", 42, location)
        r = verify(s, a)
        assert code_of(r) == (422, "code_not_found"), location
        assert "повторите через минуту" in r.body["error"]["message"]
    s.http.player("magnus", 42, new)
    assert verify(s, a).status == 200


def test_verify_with_other_nick_makes_no_request(s):
    a = user(s)
    s.http.player("magnus", 42)
    s.http.player("hikaru", 7, challenge(s, a))
    n = len(s.http.calls)
    assert code_of(verify(s, a, "hikaru")) == (422, "code_not_found") and len(s.http.calls) == n


def test_user_with_other_account_on_platform(s):
    a = user(s)
    assert link_chesscom(s, a).status == 200
    assert code_of(link_chesscom(s, a, "hikaru", 7)) == (409, "provider_already_linked")
    assert link_lichess(s, a).status == 200
    assert code_of(link_lichess(s, a, "other", "lio_second_token_1")) == (409, "provider_already_linked")


def test_player_not_found(s):
    a = user(s)
    r = post(s, a, "chesscom/challenge", {"username": "nobody"})
    assert code_of(r) == (404, "player_not_found") and r.body["error"]["field"] == "username"


@pytest.mark.parametrize("nick", ["ab", "a" * 26, "bad nick", "../x", "a?b=1", "игрок", "\u212aing", "abc\nd", 5, None])
def test_bad_nick(s, nick):
    a = user(s)
    for path in ("chesscom/challenge", "chesscom/verify"):
        r = post(s, a, path, {"username": nick})
        assert code_of(r) == (422, "validation_error") and r.body["error"]["field"] == "username"
    assert not s.http.calls


# ---------- Lichess ----------
def test_lichess_link_ignores_client_nick_and_revokes(s):
    a = user(s)
    s.http.lichess(LI_TOKEN, "drnick", "DrNick")
    r = post(s, a, "lichess", {"access_token": LI_TOKEN, "username": "somebody-else"})
    assert r.status == 200 and r.body["links"][0]["username"] == "DrNick"
    assert [(m, u) for m, u, _ in s.http.calls] == [("GET", ACCOUNT), ("DELETE", TOKEN)]
    assert all(h["Authorization"] == f"Bearer {LI_TOKEN}" for _, _, h in s.http.calls)
    assert link_lichess(s, a).status == 200  # повтор идемпотентен


@pytest.mark.parametrize("failure", [HttpError("timeout"), HttpResponse(500, b"")])
def test_revoke_failure_keeps_link_and_logs_no_token(s, caplog, failure):
    a = user(s)
    s.http.override[("DELETE", TOKEN)] = failure
    with caplog.at_level(logging.DEBUG):
        assert link_lichess(s, a).status == 200
    assert "не отозван" in caplog.text and LI_TOKEN not in caplog.text and "drnick" not in caplog.text.lower()


def test_lichess_token_rejected_or_malformed(s):
    a = user(s)
    r = post(s, a, "lichess", {"access_token": "lio_unknown_token"})
    assert code_of(r) == (422, "validation_error") and r.body["error"]["field"] == "access_token"
    n = len(s.http.calls)
    for bad in ("short", "lio_abc\r\nX-Evil: 1", "x" * 600):
        assert post(s, a, "lichess", {"access_token": bad}).status == 422
    assert len(s.http.calls) == n


# ---------- внешние API недоступны или отвечают не тем ----------
BAD = [HttpError("timeout"), HttpError("too_large"), HttpResponse(500, b""), HttpResponse(429, b""),
       HttpResponse(302, b""), HttpResponse(200, b"<html>"), HttpResponse(200, b"[1]"), HttpResponse(200, b"{}"),
       HttpResponse(200, b"\xff"), HttpResponse(200, b"[" * 100_000), HttpResponse(200, b"x" * (256 * 1024 + 1))]


@pytest.mark.parametrize("bad", BAD + [
    HttpResponse(200, b'{"player_id":"42"}'), HttpResponse(200, b'{"player_id":true}'),
    HttpResponse(200, b'{"player_id":42,"location":7}')])
def test_chesscom_unavailable(s, bad):
    a = user(s)
    s.http.player("magnus", 42)
    code = challenge(s, a)
    s.http.override[("GET", PLAYER + "magnus")] = bad
    assert code_of(verify(s, a)) == (502, "upstream_unavailable")
    assert code_of(post(s, a, "chesscom/challenge", {"username": "magnus"})) == (502, "upstream_unavailable")
    del s.http.override[("GET", PLAYER + "magnus")]
    s.http.player("magnus", 42, code)  # прежний код не пропал
    assert verify(s, a).status == 200


@pytest.mark.parametrize("bad", BAD + [HttpResponse(200, b'{"id":"Bad Id","username":"x"}'),
                                       HttpResponse(200, b'{"id":"abc","username":5}')])
def test_lichess_unavailable(s, bad):
    a = user(s)
    s.http.override[("GET", ACCOUNT)] = bad
    assert code_of(link_lichess(s, a)) == (502, "upstream_unavailable")
    assert me(s, a)["links"] == []


# ---------- конфликты, отвязка, карантин ----------
def test_two_users_simultaneously_on_one_account(s):
    a, b = user(s, 1), user(s, 2)
    s.http.player("magnus", 42)
    ca, cb = challenge(s, a), challenge(s, b)
    s.http.player("magnus", 42, f"{ca} {cb}")
    res = run_threads(2, lambda i: verify(s, [a, b][i]))
    assert sorted(r.status for r in res) == [200, 409], res
    assert next(r for r in res if r.status == 409).body["error"]["code"] == "link_conflict"


def test_unlink_cooldown_quarantine_and_return(s, clock):
    a, b = user(s, 1), user(s, 2)
    assert link_lichess(s, a).status == 200
    r = post(s, a, "unlink", {"provider": "lichess"})
    assert r.status == 200 and r.body["links"] == [] and r.body["ready"] is False
    assert post(s, a, "unlink", {"provider": "lichess"}).status == 200  # повтор безвреден
    r = link_lichess(s, b, li_token="lio_token_of_user_b")
    assert code_of(r) == (423, "link_locked")
    assert r.body["error"]["retry_after"] == 30 * 86400 and r.headers["Retry-After"] == str(30 * 86400)
    assert link_lichess(s, a).status == 200  # прежний владелец
    r = post(s, a, "unlink", {"provider": "lichess"})  # раньше срока
    assert code_of(r) == (423, "link_locked") and me(s, a)["links"]
    clock.t += 30 * 86400
    a, b = user(s, 1), user(s, 2)
    assert post(s, a, "unlink", {"provider": "lichess"}).status == 200
    clock.t += 30 * 86400
    b = user(s, 2)
    assert link_lichess(s, b, li_token="lio_token_of_user_b").status == 200


def test_unlink_validation_and_auth(s):
    a = user(s)
    r = post(s, a, "unlink", {"provider": "google"})
    assert code_of(r) == (422, "validation_error") and r.body["error"]["field"] == "provider"
    for path in ("lichess", "chesscom/challenge", "chesscom/verify", "unlink"):
        assert post(s, None, path, {}).status == 401
    assert call(s, "DELETE", "/v1/auth/links/unlink", token=a).status == 405


# ---------- режимы any / all, конфигурация ----------
@pytest.mark.parametrize("mode,after_one", [("any", True), ("all", False)])
def test_ready_modes(mode, after_one):
    s = build_system(links_required=mode)
    a = user(s)
    assert me(s, a)["ready"] is False and me(s, a)["required"] == mode
    assert link_lichess(s, a).body["ready"] is after_one
    assert link_chesscom(s, a).body["ready"] is True


def test_links_required_from_env():
    env = {"APP_ENV": "prod", "DB_HOST": "h", "DB_NAME": "n", "DB_USER": "u", "DB_PASSWORD": "p",
           "JWT_PRIVATE_KEY_PATH": "/k", "JWT_KID": "k", "GOOGLE_CLIENT_IDS": "a"}
    assert Config.from_env(env).links_required == "any"
    assert Config.from_env({**env, "LINKS_REQUIRED": "all"}).links_required == "all"
    with pytest.raises(ConfigError, match="LINKS_REQUIRED"):
        Config.from_env({**env, "LINKS_REQUIRED": "both"})


# ---------- лимиты и логи ----------
def test_per_user_limits():
    s = build_system(rate_link_challenge_per_min=2, rate_link_verify_per_min=2)
    a, b = user(s, 1), user(s, 2)
    s.http.player("magnus", 42)
    for path in ("chesscom/challenge", "chesscom/verify"):
        for _ in range(2):
            post(s, a, path, {"username": "magnus"})
        assert code_of(post(s, a, path, {"username": "magnus"})) == (429, "rate_limited")
    assert post(s, b, "chesscom/challenge", {"username": "magnus"}).status == 200


def test_global_chesscom_limit():
    s = build_system(rate_chesscom_per_min=2)
    a, b = user(s, 1), user(s, 2)
    s.http.player("magnus", 42)
    challenge(s, a)
    challenge(s, b)
    n = len(s.http.calls)
    assert code_of(post(s, a, "chesscom/challenge", {"username": "magnus"})) == (429, "rate_limited")
    assert code_of(verify(s, b)) == (429, "rate_limited") and len(s.http.calls) == n


def test_no_secrets_in_logs(s, caplog):
    a = user(s)
    s.http.player("secretnick", 42, "private-location")
    with caplog.at_level(logging.DEBUG):
        code = challenge(s, a, "secretnick")
        verify(s, a, "secretnick")
        s.http.override[("GET", PLAYER + "secretnick")] = HttpResponse(200, b"secret-body")
        verify(s, a, "secretnick")
        link_lichess(s, a, "secretli")
    text = caplog.text.lower()
    for secret in (code, "secretnick", "private-location", "secret-body", "secretli", LI_TOKEN):
        assert secret.lower() not in text
