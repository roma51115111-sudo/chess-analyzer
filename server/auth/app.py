"""Оболочка FastAPI: принимает запрос, передаёт в Api, возвращает ответ.
Запуск: uvicorn auth.app:create_app --factory --host 127.0.0.1 --port 8082 --no-access-log --no-proxy-headers
"""
from __future__ import annotations

import asyncio
import contextlib
import logging
import os
import sys
import time

from fastapi import FastAPI, Request as FRequest
from fastapi.responses import Response as FResponse
from starlette.concurrency import run_in_threadpool
from starlette.datastructures import MutableHeaders

from .accounts import AccountService, to_utc_naive
from .api import (Api, Request as ApiRequest, error_response, resolve_client_ip, safe_exc_summary)
from .config import Config, ConfigError
from .errors import ApiError, internal, payload_too_large
from .google_verify import GoogleJwksVerifier
from .links import LinkService, RequestsHttpClient
from .ratelimit import SlidingWindowLimiter
from .store import Store
from .store_mysql import MySQLStore
from .sync import SyncService
from .tokens import AccessTokenSigner

log = logging.getLogger("dkauth")
_METHODS = ["GET", "POST", "PUT", "DELETE", "PATCH", "OPTIONS", "HEAD"]


def build_production(env=os.environ) -> tuple[Api, Config, Store]:
    cfg = Config.from_env(env)
    store = MySQLStore(cfg.db_host, cfg.db_port, cfg.db_user, cfg.db_password, cfg.db_name, cfg.db_pool_size)
    signer = AccessTokenSigner.from_pem_file(cfg.jwt_private_key_path, cfg.jwt_kid, cfg.access_ttl_seconds)
    google = GoogleJwksVerifier(cfg.google_client_ids)
    accounts = AccountService(cfg, store, signer, google)
    limiter = SlidingWindowLimiter()
    links = LinkService(cfg, store, RequestsHttpClient(), limiter)
    api = Api(cfg, accounts, SyncService(cfg, store), limiter, store, links)
    return api, cfg, store


class _NoStoreMiddleware:
    """Cache-Control: no-store на всех ответах, включая те, что формирует сам фреймворк."""

    def __init__(self, app) -> None:
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        async def send_wrapper(message):
            if message["type"] == "http.response.start":
                h = MutableHeaders(scope=message)
                h["Cache-Control"] = "no-store"
                h["X-Content-Type-Options"] = "nosniff"
            await send(message)

        await self.app(scope, receive, send_wrapper)


async def _read_body(request: FRequest, limit: int) -> bytes:
    cl = request.headers.get("content-length")
    if cl and cl.isdigit() and int(cl) > limit:
        raise payload_too_large("Запрос слишком большой.")
    size = 0
    chunks: list[bytes] = []
    async for chunk in request.stream():
        size += len(chunk)
        if size > limit:
            raise payload_too_large("Запрос слишком большой.")
        chunks.append(chunk)
    return b"".join(chunks)


async def _maintenance(api: Api, store: Store, cfg: Config) -> None:
    """Фоновая очистка: раз в минуту чистим счётчики лимитов, раз в час (и при старте) данные в БД."""
    last_cleanup = -1e12
    while True:
        try:
            api.limiter.purge()
            if time.monotonic() - last_cleanup >= 3600:
                last_cleanup = time.monotonic()
                res = await run_in_threadpool(store.cleanup, to_utc_naive(time.time()), cfg.revoked_grace_days)
                log.info("очистка: удалено refresh-токенов=%s, неподтверждённых пользователей=%s",
                         res.get("refresh_tokens"), res.get("users"))
        except Exception as e:  # noqa: BLE001
            log.error("ошибка очистки: %s", safe_exc_summary(e))
        await asyncio.sleep(60)


def create_app(api: Api | None = None) -> FastAPI:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    # urllib3 в своих предупреждениях пишет URL запроса, а в нём ник игрока
    logging.getLogger("urllib3").setLevel(logging.ERROR)
    store: Store | None = None
    cfg: Config | None = None
    if api is None:
        try:
            api, cfg, store = build_production()
        except ConfigError as e:
            print(str(e), file=sys.stderr)
            sys.exit(1)
        except (OSError, ValueError) as e:
            print(f"Служба не запущена: не удалось прочитать ключ JWT ({type(e).__name__}). "
                  "Проверьте JWT_PRIVATE_KEY_PATH и права на файл.", file=sys.stderr)
            sys.exit(1)

    @contextlib.asynccontextmanager
    async def lifespan(app: FastAPI):
        task = asyncio.create_task(_maintenance(api, store, cfg)) if store is not None and cfg is not None else None
        try:
            yield
        finally:
            if task:
                task.cancel()
            close = getattr(store, "close", None)
            if close:
                close()

    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)  # CORS не подключаем
    app.add_middleware(_NoStoreMiddleware)

    @app.api_route("/{full_path:path}", methods=_METHODS, include_in_schema=False)
    async def entry(request: FRequest) -> FResponse:
        started = time.monotonic()
        method, path = request.method, request.url.path
        resp = None
        try:
            ip = resolve_client_ip(request.client.host if request.client else None,
                                   request.headers.get("x-forwarded-for"))
            route = api.preflight(method, path, ip)
            body = await _read_body(request, api.body_limit(path))
            req = ApiRequest(method, path, {k.lower(): v for k, v in request.headers.items()},
                             dict(request.query_params), body, ip)
            resp = await run_in_threadpool(api.dispatch, req, route)
        except ApiError as e:
            resp = error_response(e)
        except Exception as e:  # noqa: BLE001
            log.error("ошибка обработки запроса: %s", safe_exc_summary(e))
            resp = error_response(internal())
        ms = int((time.monotonic() - started) * 1000)
        log.info("%s %s -> %s %d мс sub=%s", method, path, resp.status, ms, resp.sub_hash or "-")
        headers = dict(resp.headers)
        content = resp.encode()
        if content:
            headers["Content-Type"] = "application/json; charset=utf-8"
        return FResponse(content=content, status_code=resp.status, headers=headers)

    return app
