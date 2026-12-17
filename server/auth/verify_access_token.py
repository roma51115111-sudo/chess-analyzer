"""Проверка access-токена Dark Knight. Самостоятельный модуль: его можно скопировать в сервис анализа.

Зависимости: PyJWT[crypto] (и cryptography). Больше ничего.

    from verify_access_token import verify_access_token, AccessTokenError
    claims = verify_access_token(token, {"dk-2026-01": open("/etc/darkknight-pub/jwt_public.pem").read()})
    claims.sub  # id пользователя
"""
# TODO: сервис анализа должен принимать JWT пользователя (verify_access_token) вместо общего ключа и проверять
# ready и plan. В самом токене этих полей нет: их отдаёт GET /v1/auth/me.
from __future__ import annotations

import time
from dataclasses import dataclass
from functools import lru_cache
from typing import Mapping

import jwt
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from cryptography.hazmat.primitives.serialization import load_pem_public_key

ISSUER = "darkknight-auth"
AUDIENCE = "darkknight-api"
ALGORITHM = "EdDSA"


class AccessTokenError(Exception):
    """Токен не принят. reason: короткая причина для логов (без самого токена)."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


@dataclass(frozen=True)
class AccessClaims:
    sub: str
    email: str
    iat: int
    exp: int
    kid: str


@lru_cache(maxsize=16)
def _load_public(pem: bytes) -> Ed25519PublicKey:
    key = load_pem_public_key(pem)
    if not isinstance(key, Ed25519PublicKey):
        raise AccessTokenError("key_type")
    return key


def _is_int(v: object) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def verify_access_token(token: str, keys: Mapping[str, str | bytes], *, issuer: str = ISSUER,
                        audience: str = AUDIENCE, leeway: int = 10,
                        now: float | None = None) -> AccessClaims:
    """Проверяет подпись (только EdDSA), kid, iss, aud, exp, iat. Бросает AccessTokenError."""
    if not isinstance(token, str) or not token or len(token) > 4096:
        raise AccessTokenError("malformed")
    try:
        header = jwt.get_unverified_header(token)
    except jwt.PyJWTError:
        raise AccessTokenError("malformed") from None
    if header.get("alg") != ALGORITHM:
        raise AccessTokenError("alg")
    kid = header.get("kid")
    pem = keys.get(kid) if isinstance(kid, str) else None
    if pem is None:
        raise AccessTokenError("kid")
    try:
        public = _load_public(pem.encode() if isinstance(pem, str) else pem)
    except AccessTokenError:
        raise
    except Exception:
        raise AccessTokenError("key_load") from None
    try:
        payload = jwt.decode(
            token, public, algorithms=[ALGORITHM], audience=audience, issuer=issuer, leeway=leeway,
            options={"verify_exp": False, "verify_iat": False,
                     "require": ["exp", "iat", "sub", "iss", "aud"]},
        )
    except jwt.InvalidAudienceError:
        raise AccessTokenError("aud") from None
    except jwt.InvalidIssuerError:
        raise AccessTokenError("iss") from None
    except jwt.InvalidSignatureError:
        raise AccessTokenError("signature") from None
    except jwt.PyJWTError:
        raise AccessTokenError("invalid") from None

    t = time.time() if now is None else now
    exp, iat, sub, email = payload.get("exp"), payload.get("iat"), payload.get("sub"), payload.get("email")
    if not (_is_int(exp) and _is_int(iat)):
        raise AccessTokenError("claims")
    if t > exp + leeway:
        raise AccessTokenError("expired")
    if iat > t + leeway:
        raise AccessTokenError("iat_future")
    if not isinstance(sub, str) or not sub or not isinstance(email, str):
        raise AccessTokenError("claims")
    return AccessClaims(sub=sub, email=email, iat=iat, exp=exp, kid=kid)
