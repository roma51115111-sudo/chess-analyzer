from __future__ import annotations

import json
import threading
import time
from abc import ABC, abstractmethod
from dataclasses import dataclass
from typing import Callable

import jwt

GOOGLE_JWKS_URL = "https://www.googleapis.com/oauth2/v3/certs"
GOOGLE_ISSUERS = ("accounts.google.com", "https://accounts.google.com")


class GoogleVerifyError(Exception):
    """Токен Google не принят. reason: короткая причина для логов (без токена)."""

    def __init__(self, reason: str, *, unavailable: bool = False) -> None:
        super().__init__(reason)
        self.reason = reason
        self.unavailable = unavailable  # true: не смогли получить ключи Google (вина не клиента)


@dataclass(frozen=True)
class GoogleIdentity:
    sub: str
    email: str
    email_verified: bool
    iat: int


class GoogleVerifier(ABC):
    @abstractmethod
    def verify(self, id_token: str) -> GoogleIdentity:
        """Возвращает личность или бросает GoogleVerifyError."""


def _default_fetch() -> tuple[dict, int]:
    import requests

    r = requests.get(GOOGLE_JWKS_URL, timeout=5)
    r.raise_for_status()
    max_age = 3600
    for part in r.headers.get("Cache-Control", "").split(","):
        part = part.strip().lower()
        if part.startswith("max-age="):
            try:
                max_age = int(part[8:])
            except ValueError:
                pass
    return r.json(), max_age


class GoogleJwksVerifier(GoogleVerifier):
    """Проверяет Google ID token: подпись RS256 по ключам Google (кэш), iss, aud, exp, email_verified.

    aud сравнивается строго со списком client_ids. Ключи кэшируются на max-age из ответа Google
    (от 5 минут до суток); при неизвестном kid ключи перезапрашиваются не чаще раза в минуту.
    """

    def __init__(self, client_ids: tuple[str, ...] | list[str],
                 fetch: Callable[[], tuple[dict, int]] = _default_fetch,
                 clock: Callable[[], float] = time.time, leeway: int = 10) -> None:
        self._ids = tuple(client_ids)
        self._fetch = fetch
        self._clock = clock
        self._leeway = leeway
        self._lock = threading.Lock()
        self._keys: dict[str, object] = {}
        self._expires = 0.0
        self._last_fetch = -1e12

    def _refresh_locked(self) -> None:
        try:
            jwks, max_age = self._fetch()
            keys: dict[str, object] = {}
            for jwk in jwks.get("keys", []):
                if jwk.get("kty") == "RSA" and jwk.get("kid"):
                    keys[jwk["kid"]] = jwt.algorithms.RSAAlgorithm.from_jwk(json.dumps(jwk))
        except Exception:
            raise GoogleVerifyError("jwks_unavailable", unavailable=True) from None
        if not keys:
            raise GoogleVerifyError("jwks_unavailable", unavailable=True)
        now = self._clock()
        self._keys = keys
        self._last_fetch = now
        self._expires = now + min(max(max_age, 300), 86400)

    def _key_for(self, kid: str):
        with self._lock:
            now = self._clock()
            if now >= self._expires:
                self._refresh_locked()
            key = self._keys.get(kid)
            if key is None and now - self._last_fetch >= 60:
                self._refresh_locked()  # Google мог сменить ключи
                key = self._keys.get(kid)
            return key

    def verify(self, id_token: str) -> GoogleIdentity:
        if not isinstance(id_token, str) or not id_token or len(id_token) > 4096:
            raise GoogleVerifyError("malformed")
        try:
            header = jwt.get_unverified_header(id_token)
        except jwt.PyJWTError:
            raise GoogleVerifyError("malformed") from None
        if header.get("alg") != "RS256":
            raise GoogleVerifyError("alg")
        kid = header.get("kid")
        if not isinstance(kid, str) or not kid:
            raise GoogleVerifyError("kid")
        key = self._key_for(kid)
        if key is None:
            raise GoogleVerifyError("kid")
        try:
            claims = jwt.decode(
                id_token, key, algorithms=["RS256"],
                options={"verify_aud": False, "verify_iss": False, "verify_exp": False,
                         "verify_iat": False, "verify_nbf": False, "require": ["exp", "iss", "aud", "sub"]},
            )
        except jwt.InvalidSignatureError:
            raise GoogleVerifyError("signature") from None
        except jwt.PyJWTError:
            raise GoogleVerifyError("invalid") from None

        if claims.get("iss") not in GOOGLE_ISSUERS:
            raise GoogleVerifyError("iss")
        aud = claims.get("aud")
        if not isinstance(aud, str) or aud not in self._ids:
            raise GoogleVerifyError("aud")
        now = self._clock()
        exp, iat = claims.get("exp"), claims.get("iat", 0)
        if isinstance(exp, bool) or not isinstance(exp, (int, float)):
            raise GoogleVerifyError("claims")
        if now > exp + self._leeway:
            raise GoogleVerifyError("expired")
        nbf = claims.get("nbf")
        if isinstance(nbf, (int, float)) and not isinstance(nbf, bool) and nbf > now + self._leeway:
            raise GoogleVerifyError("nbf")
        if isinstance(iat, bool) or not isinstance(iat, (int, float)):
            iat = 0
        if iat > now + self._leeway:
            raise GoogleVerifyError("iat_future")
        sub, email = claims.get("sub"), claims.get("email")
        if not isinstance(sub, str) or not sub or len(sub) > 255:
            raise GoogleVerifyError("sub")
        if not isinstance(email, str) or not email:
            raise GoogleVerifyError("email")
        verified = claims.get("email_verified")
        if verified is not True and verified != "true":
            raise GoogleVerifyError("email_not_verified")
        return GoogleIdentity(sub=sub, email=email, email_verified=True, iat=int(iat))
