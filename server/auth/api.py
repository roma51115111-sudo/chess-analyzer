"""Маршрутизатор API без привязки к веб-фреймворку: весь HTTP-контракт проверяется тестами через Api.handle().
FastAPI (app.py) только передаёт сюда запрос и возвращает ответ."""
from __future__ import annotations

import hashlib
import ipaddress
import json
import logging
import os
from dataclasses import dataclass, field
from typing import Any, Callable

from .accounts import AccountService
from .config import Config
from .errors import (ApiError, internal, method_not_allowed, not_found, payload_too_large, unauthorized)
from .links import LinkService
from .ratelimit import SlidingWindowLimiter
from .store import Store, UserGone
from .sync import SyncService
from .validation import parse_json_object, req_str

log = logging.getLogger("dkauth")


@dataclass
class Request:
    method: str
    path: str
    headers: dict[str, str] = field(default_factory=dict)  # ключи в нижнем регистре
    query: dict[str, str] = field(default_factory=dict)
    body: bytes = b""
    client_ip: str = "unknown"


@dataclass
class Response:
    status: int
    body: dict[str, Any] | None = None
    headers: dict[str, str] = field(default_factory=dict)
    sub_hash: str | None = None
    error_code: str | None = None

    def encode(self) -> bytes:
        if self.body is None:
            return b""
        return json.dumps(self.body, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def short_hash(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()[:8]


def safe_exc_summary(e: BaseException) -> str:
    """Тип и место ошибки без текста сообщения: в нём могут оказаться токены, почта или SQL."""
    tb = e.__traceback__
    where = ""
    while tb is not None and tb.tb_next is not None:
        tb = tb.tb_next
    if tb is not None:
        where = f" в {os.path.basename(tb.tb_frame.f_code.co_filename)}:{tb.tb_lineno}"
    code = e.args[0] if e.args and isinstance(e.args[0], int) else None
    return f"{type(e).__name__}{where}" + (f" (код {code})" if code is not None else "")


def resolve_client_ip(peer: str | None, forwarded_for: str | None) -> str:
    """X-Forwarded-For учитывается только для запросов с 127.0.0.1 (то есть от nginx).
    Берётся последний элемент: его дописал nginx, всё левее мог прислать сам клиент."""
    peer = peer or "unknown"
    if peer in ("127.0.0.1", "::1") and forwarded_for:
        last = forwarded_for.split(",")[-1].strip()
        try:
            return str(ipaddress.ip_address(last))
        except ValueError:
            return peer
    return peer


def error_response(e: ApiError) -> Response:
    headers = {"Cache-Control": "no-store"}
    if e.retry_after is not None:
        headers["Retry-After"] = str(e.retry_after)
    if e.status == 405:
        headers["Allow"] = "GET, POST, PUT"
    return Response(e.status, e.body(), headers, error_code=e.code)


@dataclass(frozen=True)
class Route:
    handler: Callable[[Request, Any], tuple[int, dict | None]]
    group: str  # "auth" | "sync" | "open": для лимита по IP
    needs_auth: bool


class Api:
    def __init__(self, cfg: Config, accounts: AccountService, sync: SyncService, limiter: SlidingWindowLimiter,
                 store: Store, links: LinkService) -> None:
        self.cfg = cfg
        self.accounts = accounts
        self.sync = sync
        self.limiter = limiter
        self.store = store
        self.links = links
        self._routes: dict[tuple[str, str], Route] = {
            ("POST", "/v1/auth/google"): Route(self._google, "auth", False),
            ("POST", "/v1/auth/refresh"): Route(self._refresh, "auth", False),
            ("POST", "/v1/auth/logout"): Route(self._logout, "auth", False),
            ("GET", "/v1/auth/me"): Route(self._me, "auth", True),
            ("POST", "/v1/auth/account/delete"): Route(self._delete, "auth", True),
            ("POST", "/v1/auth/links/lichess"): Route(self._link_lichess, "auth", True),
            ("POST", "/v1/auth/links/chesscom/challenge"): Route(self._chesscom_challenge, "auth", True),
            ("POST", "/v1/auth/links/chesscom/verify"): Route(self._chesscom_verify, "auth", True),
            ("POST", "/v1/auth/links/unlink"): Route(self._unlink, "auth", True),
            ("GET", "/v1/auth/.well-known/jwks.json"): Route(self._jwks, "open", False),
            ("GET", "/v1/auth/health"): Route(self._health, "open", False),
            ("GET", "/v1/sync/items"): Route(self._get_items, "sync", True),
            ("PUT", "/v1/sync/items"): Route(self._put_items, "sync", True),
            ("GET", "/v1/sync/status"): Route(self._status, "sync", True),
        }
        self._paths = {p for (_, p) in self._routes}

    # ----- этапы обработки (адаптер вызывает их по отдельности, чтобы читать тело асинхронно) -----
    def preflight(self, method: str, path: str, client_ip: str) -> Route:
        route = self._routes.get((method, path))
        if route is None:
            raise method_not_allowed() if path in self._paths else not_found()
        limit = self.cfg.rate_auth_ip_per_min if route.group == "auth" else self.cfg.rate_ip_per_min
        self.limiter.check(f"ip:{route.group}:{client_ip}", limit)
        return route

    def body_limit(self, path: str) -> int:
        return self.cfg.max_auth_body_bytes if path.startswith("/v1/auth/") else self.cfg.max_body_bytes

    def dispatch(self, req: Request, route: Route) -> Response:
        sub_hash: str | None = None
        try:
            user = None
            if route.needs_auth:
                user = self.accounts.authenticate(req.headers.get("authorization"))
                sub_hash = short_hash(user.id)
                self.limiter.check(f"sub:{user.id}", self.cfg.rate_sub_per_min)
            status, body = route.handler(req, user)
            resp = Response(status, body, {"Cache-Control": "no-store"})
        except ApiError as e:
            resp = error_response(e)
        except UserGone:
            resp = error_response(unauthorized())
        except Exception as e:  # noqa: BLE001: любая неожиданность -> 500 без подробностей наружу
            log.error("необработанная ошибка: %s", safe_exc_summary(e))
            resp = error_response(internal())
        resp.sub_hash = sub_hash
        return resp

    def handle(self, req: Request) -> Response:
        try:
            route = self.preflight(req.method, req.path, req.client_ip)
            if len(req.body) > self.body_limit(req.path):
                raise payload_too_large("Запрос слишком большой.")
        except ApiError as e:
            return error_response(e)
        return self.dispatch(req, route)

    # ----- обработчики -----
    def _google(self, req, user):
        body = parse_json_object(req.body)
        return 200, self.accounts.login_google(req_str(body, "id_token", 10, 4096))

    def _refresh(self, req, user):
        body = parse_json_object(req.body)
        return 200, self.accounts.refresh(req_str(body, "refresh_token", 20, 200))

    def _logout(self, req, user):
        body = parse_json_object(req.body)
        self.accounts.logout(req_str(body, "refresh_token", 20, 200))
        return 204, None

    def _me(self, req, user):
        return 200, self._me_body(user)

    def _me_body(self, user) -> dict:
        return {**self.accounts.me(user), **self.links.state(user)}

    # после привязки и отвязки отдаём то же, что /me: клиенту не нужен второй запрос
    def _link_lichess(self, req, user):
        body = parse_json_object(req.body)
        self.links.link_lichess(user, req_str(body, "access_token", 10, 512))
        return 200, self._me_body(user)

    def _chesscom_challenge(self, req, user):
        body = parse_json_object(req.body)
        return 200, self.links.chesscom_challenge(user, req_str(body, "username", 1, 64))

    def _chesscom_verify(self, req, user):
        body = parse_json_object(req.body)
        self.links.chesscom_verify(user, req_str(body, "username", 1, 64))
        return 200, self._me_body(user)

    def _unlink(self, req, user):
        body = parse_json_object(req.body)
        self.links.unlink(user, req_str(body, "provider", 1, 12))
        return 200, self._me_body(user)

    def _delete(self, req, user):
        body = parse_json_object(req.body)
        self.accounts.delete_account(user, req_str(body, "id_token", 10, 4096))
        return 204, None

    def _jwks(self, req, user):
        return 200, self.accounts.jwks()

    def _health(self, req, user):
        self.store.ping()
        return 200, {"status": "ok"}

    def _get_items(self, req, user):
        return 200, self.sync.get_items(user, req.query)

    def _put_items(self, req, user):
        return 200, self.sync.put_items(user, parse_json_object(req.body))

    def _status(self, req, user):
        return 200, self.sync.status(user)
