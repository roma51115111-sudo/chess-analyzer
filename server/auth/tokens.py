from __future__ import annotations

import base64
import hashlib
import secrets
import time

import jwt
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import (Encoding, NoEncryption, PrivateFormat,
                                                          PublicFormat, load_pem_private_key)

from .verify_access_token import ALGORITHM, AUDIENCE, ISSUER


def _b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


class AccessTokenSigner:
    """Выпускает access-токены (EdDSA, Ed25519). Приватный ключ только здесь."""

    def __init__(self, private_key: Ed25519PrivateKey, kid: str, ttl_seconds: int = 900) -> None:
        if not isinstance(private_key, Ed25519PrivateKey):
            raise ValueError("Нужен приватный ключ Ed25519")
        self._key = private_key
        self.kid = kid
        self.ttl = ttl_seconds
        self._public_pem = private_key.public_key().public_bytes(
            Encoding.PEM, PublicFormat.SubjectPublicKeyInfo).decode("ascii")
        raw = private_key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
        self._jwk = {"kty": "OKP", "crv": "Ed25519", "x": _b64u(raw), "kid": kid, "use": "sig", "alg": ALGORITHM}

    @classmethod
    def from_pem_file(cls, path: str, kid: str, ttl_seconds: int = 900) -> "AccessTokenSigner":
        with open(path, "rb") as f:
            key = load_pem_private_key(f.read(), password=None)
        return cls(key, kid, ttl_seconds)  # type: ignore[arg-type]

    @classmethod
    def generate(cls, kid: str = "test-kid", ttl_seconds: int = 900) -> "AccessTokenSigner":
        return cls(Ed25519PrivateKey.generate(), kid, ttl_seconds)

    def private_pem(self) -> bytes:
        """Нужен только тестам и скриптам генерации."""
        return self._key.private_bytes(Encoding.PEM, PrivateFormat.PKCS8, NoEncryption())

    @property
    def public_pem(self) -> str:
        return self._public_pem

    @property
    def keys(self) -> dict[str, str]:
        return {self.kid: self._public_pem}

    def jwks(self) -> dict:
        return {"keys": [dict(self._jwk)]}

    def issue(self, user_id: str, email: str, now: float | None = None) -> str:
        t = int(time.time() if now is None else now)
        claims = {"iss": ISSUER, "aud": AUDIENCE, "sub": user_id, "email": email, "iat": t, "exp": t + self.ttl}
        return jwt.encode(claims, self._key, algorithm=ALGORITHM, headers={"kid": self.kid})


def new_refresh_token() -> tuple[str, str]:
    """(токен для клиента, SHA-256 хэш для БД). 256 случайных бит."""
    token = secrets.token_urlsafe(32)
    return token, hash_refresh(token)


def hash_refresh(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()
