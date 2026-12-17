from __future__ import annotations

import hmac
import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Callable

from .config import Config
from .errors import ApiError, google_failed, invalid_token, unauthorized
from .google_verify import GoogleIdentity, GoogleVerifier, GoogleVerifyError
from .store import Store, User, UserGone
from .tokens import AccessTokenSigner, hash_refresh, new_refresh_token
from .validation import normalize_email
from .verify_access_token import AccessTokenError, verify_access_token


def to_utc_naive(ts: float) -> datetime:
    return datetime.fromtimestamp(ts, timezone.utc).replace(tzinfo=None)


def parse_bearer(header: str | None) -> str | None:
    if not header:
        return None
    parts = header.split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return None
    token = parts[1].strip()
    return token if token and len(token) <= 4096 else None


class AccountService:
    def __init__(self, cfg: Config, store: Store, signer: AccessTokenSigner, google: GoogleVerifier,
                 clock: Callable[[], float] = time.time) -> None:
        self.cfg = cfg
        self.store = store
        self.signer = signer
        self.google = google
        self.clock = clock

    # ----- выдача токенов -----
    def _now(self) -> datetime:
        return to_utc_naive(self.clock())

    def _tokens(self, user: User, refresh_token: str) -> dict:
        return {
            "access_token": self.signer.issue(user.id, user.email, self.clock()),
            "refresh_token": refresh_token,
            "expires_in": self.signer.ttl,
            "user": {"id": user.id, "email": user.email},
        }

    def issue_session(self, user: User) -> dict:
        """Новая цепочка refresh-токенов + access-токен (используется при входе и в dev-скрипте)."""
        token, token_hash = new_refresh_token()
        now = self._now()
        self.store.create_refresh(user.id, str(uuid.uuid4()), token_hash,
                                  now + timedelta(days=self.cfg.refresh_ttl_days), now)
        return self._tokens(user, token)

    def _verify_google(self, id_token: str) -> GoogleIdentity:
        try:
            return self.google.verify(id_token)
        except GoogleVerifyError as e:
            if e.unavailable:
                raise ApiError(500, "internal", "Не удалось проверить вход через Google. Попробуйте позже.") from None
            raise google_failed() from None

    # ----- эндпоинты -----
    def login_google(self, id_token: str) -> dict:
        ident = self._verify_google(id_token)
        email = normalize_email(ident.email)
        user = self.store.login_google(ident.sub, email, self._now())
        return self.issue_session(user)

    def refresh(self, refresh_token: str) -> dict:
        new_token, new_hash = new_refresh_token()
        now = self._now()
        res = self.store.rotate_refresh(hash_refresh(refresh_token), new_hash,
                                        now + timedelta(days=self.cfg.refresh_ttl_days), now)
        if res.status != "ok" or res.user_id is None:
            raise invalid_token()
        user = self.store.get_user(res.user_id)
        if user is None:
            raise invalid_token()
        return self._tokens(user, new_token)

    def logout(self, refresh_token: str) -> None:
        self.store.revoke_family_by_hash(hash_refresh(refresh_token), self._now())

    def me(self, user: User) -> dict:
        return {"id": user.id, "email": user.email, "providers": self.store.providers(user.id)}

    def delete_account(self, user: User, id_token: str) -> None:
        ident = self._verify_google(id_token)
        age = self.clock() - ident.iat
        if age > self.cfg.delete_max_token_age_seconds:
            raise google_failed("Подтвердите вход через Google ещё раз: сессия Google слишком старая.")
        mine = self.store.identity_subs(user.id, "google")
        if not any(hmac.compare_digest(s.encode("utf-8"), ident.sub.encode("utf-8")) for s in mine):
            raise google_failed("Этот аккаунт Google не привязан к вашему аккаунту Dark Knight.")
        self.store.delete_user(user.id)

    def jwks(self) -> dict:
        return self.signer.jwks()

    # ----- проверка access-токена -----
    def authenticate(self, authorization: str | None) -> User:
        token = parse_bearer(authorization)
        if token is None:
            raise unauthorized()
        try:
            claims = verify_access_token(token, self.signer.keys, now=self.clock())
            uuid.UUID(claims.sub)
        except (AccessTokenError, ValueError):
            # плохой или просроченный ACCESS-токен: клиент обновит его через /refresh и повторит запрос.
            # Код invalid_token зарезервирован за /refresh («сессия мертва, нужен новый вход»).
            raise unauthorized() from None
        user = self.store.get_user(claims.sub)
        if user is None:
            raise unauthorized()  # пользователя удалили после выдачи токена
        return user
