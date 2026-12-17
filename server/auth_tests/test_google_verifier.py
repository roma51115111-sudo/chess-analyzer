import json

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa

from auth.google_verify import GoogleJwksVerifier, GoogleVerifyError
from conftest import Clock

CLIENT = "client-a.apps.googleusercontent.com"


class Google:
    """Подставной Google: свой RSA-ключ, JWKS и счётчик обращений за ключами."""

    def __init__(self, kid="kid-1"):
        self.clock = Clock()
        self.keys = {}
        self.fetches = 0
        self.fail = False
        self.max_age = 3600
        self.add_key(kid)
        self.kid = kid

    def add_key(self, kid):
        self.keys[kid] = rsa.generate_private_key(public_exponent=65537, key_size=2048)

    def fetch(self):
        self.fetches += 1
        if self.fail:
            raise OSError("network down")
        out = []
        for kid, k in self.keys.items():
            jwk = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(k.public_key()))
            jwk.update({"kid": kid, "alg": "RS256", "use": "sig"})
            out.append(jwk)
        return {"keys": out}, self.max_age

    def verifier(self):
        return GoogleJwksVerifier((CLIENT,), fetch=self.fetch, clock=self.clock)

    def token(self, key=None, kid=None, alg="RS256", **over):
        t = self.clock()
        claims = {"iss": "https://accounts.google.com", "aud": CLIENT, "sub": "g-1", "email": "User@Example.com",
                  "email_verified": True, "iat": int(t), "exp": int(t) + 3600}
        claims.update(over)
        claims = {k: v for k, v in claims.items() if v is not None}
        return jwt.encode(claims, key or self.keys[self.kid], algorithm=alg, headers={"kid": kid or self.kid})


def reason(v, token):
    with pytest.raises(GoogleVerifyError) as ei:
        v.verify(token)
    return ei.value.reason


def test_valid_token():
    g = Google()
    ident = g.verifier().verify(g.token())
    assert ident.sub == "g-1" and ident.email == "User@Example.com" and ident.email_verified


def test_both_google_issuers_accepted_and_others_rejected():
    g = Google()
    v = g.verifier()
    assert v.verify(g.token(iss="accounts.google.com")).sub == "g-1"
    assert reason(v, g.token(iss="https://evil.example")) == "iss"
    assert reason(v, g.token(iss="accounts.google.com.evil.example")) == "iss"


def test_audience_must_be_in_list():
    g = Google()
    v = g.verifier()
    assert reason(v, g.token(aud="someone-elses-client")) == "aud"
    assert reason(v, g.token(aud=[CLIENT])) == "aud"  # список не принимаем
    assert reason(v, g.token(aud=None)) == "invalid"


def test_expired_token_rejected():
    g = Google()
    v = g.verifier()
    tok = g.token()
    g.clock.t += 3600 + 11
    assert reason(v, tok) == "expired"


def test_email_verified_must_be_true():
    g = Google()
    v = g.verifier()
    assert reason(v, g.token(email_verified=False)) == "email_not_verified"
    assert reason(v, g.token(email_verified=None)) == "email_not_verified"
    assert reason(v, g.token(email_verified="false")) == "email_not_verified"
    assert v.verify(g.token(email_verified="true")).sub == "g-1"


def test_missing_email_or_sub():
    g = Google()
    v = g.verifier()
    assert reason(v, g.token(email=None)) == "email"
    assert reason(v, g.token(sub=None)) == "invalid"


def test_signature_from_foreign_key_rejected():
    g = Google()
    v = g.verifier()
    foreign = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    assert reason(v, g.token(key=foreign)) == "signature"


def test_alg_none_and_hs256_rejected():
    g = Google()
    v = g.verifier()
    claims = {"iss": "https://accounts.google.com", "aud": CLIENT, "sub": "g-1", "email": "a@b.c",
              "email_verified": True, "iat": int(g.clock()), "exp": int(g.clock()) + 3600}
    assert reason(v, jwt.encode(claims, None, algorithm="none", headers={"kid": g.kid})) == "alg"
    assert reason(v, jwt.encode(claims, "secret-key-of-enough-length-1234567", algorithm="HS256",
                                headers={"kid": g.kid})) == "alg"
    assert reason(v, "garbage") == "malformed"


def test_keys_are_cached():
    g = Google()
    v = g.verifier()
    v.verify(g.token())
    v.verify(g.token())
    assert g.fetches == 1
    g.clock.t += 3600 + 1  # кэш истёк
    v.verify(g.token())
    assert g.fetches == 2


def test_unknown_kid_refetches_at_most_once_per_minute():
    g = Google()
    v = g.verifier()
    v.verify(g.token())
    assert g.fetches == 1
    g.add_key("kid-2")  # Google выпустил новый ключ
    tok = g.token(kid="kid-2", key=g.keys["kid-2"])
    assert reason(v, tok) == "kid"  # слишком рано: перезапрос не чаще раза в минуту
    assert g.fetches == 1
    g.clock.t += 61
    tok = g.token(kid="kid-2", key=g.keys["kid-2"])
    assert v.verify(tok).sub == "g-1"
    assert g.fetches == 2


def test_jwks_unavailable_is_flagged():
    g = Google()
    g.fail = True
    with pytest.raises(GoogleVerifyError) as ei:
        g.verifier().verify(g.token())
    assert ei.value.unavailable is True


def test_full_login_through_api_with_real_verifier():
    """Вход через Api с настоящей проверкой подписи Google (RSA + JWKS), а не подставной."""
    from conftest import build_system, call

    g = Google()
    s = build_system(clock=g.clock)
    s.accounts.google = g.verifier()
    ok = call(s, "POST", "/v1/auth/google", {"id_token": g.token(email="Real@Example.com")})
    assert ok.status == 200 and ok.body["user"]["email"] == "real@example.com"
    bad_aud = call(s, "POST", "/v1/auth/google", {"id_token": g.token(aud="other-client")})
    assert bad_aud.status == 401 and bad_aud.body["error"]["code"] == "google_failed"
    unverified = call(s, "POST", "/v1/auth/google", {"id_token": g.token(email_verified=False)})
    assert unverified.status == 401 and len(s.store.users) == 1
    g.fail = True
    g.clock.t += 7200  # кэш ключей истёк, а Google недоступен
    down = call(s, "POST", "/v1/auth/google", {"id_token": g.token()})
    assert down.status == 500 and down.body["error"]["code"] == "internal"
