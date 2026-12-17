import base64
import hashlib
import hmac
import json

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat, load_pem_public_key

from auth.tokens import AccessTokenSigner, hash_refresh, new_refresh_token
from auth.verify_access_token import AUDIENCE, ISSUER, AccessTokenError, verify_access_token

NOW = 1_800_000_000


def forge(signer, **over):
    claims = {"iss": ISSUER, "aud": AUDIENCE, "sub": "11111111-1111-4111-8111-111111111111",
              "email": "a@b.c", "iat": NOW, "exp": NOW + 900}
    claims.update(over)
    claims = {k: v for k, v in claims.items() if v is not None}
    return jwt.encode(claims, signer._key, algorithm="EdDSA", headers={"kid": signer.kid})


def reason(token, signer, now=NOW):
    with pytest.raises(AccessTokenError) as ei:
        verify_access_token(token, signer.keys, now=now)
    return ei.value.reason


def test_valid_token_roundtrip():
    s = AccessTokenSigner.generate("k1")
    tok = s.issue("11111111-1111-4111-8111-111111111111", "a@b.c", now=NOW)
    c = verify_access_token(tok, s.keys, now=NOW + 5)
    assert c.sub == "11111111-1111-4111-8111-111111111111" and c.email == "a@b.c"
    assert c.exp - c.iat == 900 and c.kid == "k1"
    h = jwt.get_unverified_header(tok)
    assert h["alg"] == "EdDSA" and h["kid"] == "k1"


def test_expired_and_leeway():
    s = AccessTokenSigner.generate("k1")
    tok = s.issue("11111111-1111-4111-8111-111111111111", "a@b.c", now=NOW)
    assert verify_access_token(tok, s.keys, now=NOW + 900 + 5).sub  # в пределах допуска 10 с
    assert reason(tok, s, now=NOW + 900 + 11) == "expired"


def test_wrong_audience_and_issuer():
    s = AccessTokenSigner.generate("k1")
    assert reason(forge(s, aud="other-api"), s) == "aud"
    assert reason(forge(s, iss="evil"), s) == "iss"


def test_signature_from_other_key_rejected():
    s = AccessTokenSigner.generate("k1")
    attacker = AccessTokenSigner.generate("k1")  # тот же kid, другой ключ
    assert reason(forge(attacker), s) == "signature"


def test_alg_none_rejected():
    s = AccessTokenSigner.generate("k1")
    claims = {"iss": ISSUER, "aud": AUDIENCE, "sub": "x", "email": "a@b.c", "iat": NOW, "exp": NOW + 900}
    tok = jwt.encode(claims, None, algorithm="none", headers={"kid": "k1"})
    assert reason(tok, s) == "alg"


def test_hs256_with_public_key_as_secret_rejected():
    s = AccessTokenSigner.generate("k1")

    def b64(b):
        return base64.urlsafe_b64encode(b).rstrip(b"=").decode()

    head = b64(json.dumps({"alg": "HS256", "typ": "JWT", "kid": "k1"}).encode())
    body = b64(json.dumps({"iss": ISSUER, "aud": AUDIENCE, "sub": "x", "email": "a@b.c",
                           "iat": NOW, "exp": NOW + 900}).encode())
    sig = b64(hmac.new(s.public_pem.encode(), f"{head}.{body}".encode(), hashlib.sha256).digest())
    assert reason(f"{head}.{body}.{sig}", s) == "alg"


def test_unknown_kid_and_garbage():
    s = AccessTokenSigner.generate("k1")
    other = AccessTokenSigner.generate("other-kid")
    assert reason(forge(other), s) == "kid"
    assert reason("not-a-jwt", s) == "malformed"
    assert reason("", s) == "malformed"
    assert reason("a" * 5000, s) == "malformed"


def test_required_claims():
    s = AccessTokenSigner.generate("k1")
    for missing in ("exp", "iat", "sub", "iss", "aud"):
        assert reason(forge(s, **{missing: None}), s) == "invalid"
    assert reason(forge(s, email=None), s) == "claims"


def test_iat_in_future_rejected():
    s = AccessTokenSigner.generate("k1")
    assert reason(forge(s, iat=NOW + 3600, exp=NOW + 4500), s) == "iat_future"


def test_jwks_matches_public_key():
    s = AccessTokenSigner.generate("k1")
    jwk = s.jwks()["keys"][0]
    assert jwk["kty"] == "OKP" and jwk["crv"] == "Ed25519" and jwk["kid"] == "k1"
    raw = base64.urlsafe_b64decode(jwk["x"] + "==")
    pub = load_pem_public_key(s.public_pem.encode())
    assert raw == pub.public_bytes(Encoding.Raw, PublicFormat.Raw)
    assert isinstance(Ed25519PublicKey.from_public_bytes(raw), Ed25519PublicKey)


def test_refresh_token_is_256_bits_and_hashed():
    t1, h1 = new_refresh_token()
    t2, h2 = new_refresh_token()
    assert t1 != t2 and h1 != h2
    assert len(base64.urlsafe_b64decode(t1 + "=")) == 32
    assert h1 == hash_refresh(t1) and len(h1) == 64 and t1 not in h1
