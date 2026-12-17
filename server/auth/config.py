from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Mapping

_KIND_RE = re.compile(r"^[a-z0-9_]{1,24}$")


class ConfigError(Exception):
    """Не хватает обязательных переменных или значение неверно. Текст называет, какие именно."""


@dataclass(frozen=True)
class Config:
    app_env: str
    db_host: str
    db_port: int
    db_name: str
    db_user: str
    db_password: str
    jwt_private_key_path: str
    jwt_kid: str
    google_client_ids: tuple[str, ...]
    sync_kinds: tuple[str, ...] = ("analysis",)

    # синхронизация
    max_payload_bytes: int = 256 * 1024
    max_items_per_request: int = 50
    max_body_bytes: int = 1024 * 1024
    max_auth_body_bytes: int = 8 * 1024
    max_user_items: int = 1000
    max_user_bytes: int = 20 * 1024 * 1024

    # токены
    access_ttl_seconds: int = 900
    refresh_ttl_days: int = 60
    revoked_grace_days: int = 7
    delete_max_token_age_seconds: int = 600

    # лимиты запросов (в минуту)
    rate_ip_per_min: int = 120
    rate_auth_ip_per_min: int = 20
    rate_sub_per_min: int = 120

    db_pool_size: int = 8

    # привязка шахматных аккаунтов
    links_required: str = "any"  # "any": достаточно одной привязки | "all": нужны обе
    rate_link_challenge_per_min: int = 5  # на пользователя
    rate_link_verify_per_min: int = 5  # на пользователя
    rate_chesscom_per_min: int = 60  # все исходящие вызовы к chess.com вместе

    @property
    def is_dev(self) -> bool:
        return self.app_env == "dev"

    @classmethod
    def from_env(cls, env: Mapping[str, str]) -> "Config":
        problems: list[str] = []

        def req(name: str) -> str:
            v = (env.get(name) or "").strip()
            if not v:
                problems.append(f"{name}: обязательная переменная не задана")
            return v

        def opt_int(name: str, default: int, lo: int = 1, hi: int = 2**31) -> int:
            raw = (env.get(name) or "").strip()
            if not raw:
                return default
            try:
                v = int(raw)
            except ValueError:
                problems.append(f"{name}: нужно целое число, получено {raw!r}")
                return default
            if not lo <= v <= hi:
                problems.append(f"{name}: допустимо от {lo} до {hi}")
                return default
            return v

        app_env = req("APP_ENV")
        if app_env and app_env not in ("dev", "prod"):
            problems.append("APP_ENV: допустимо только dev или prod")
        db_host = req("DB_HOST")
        db_name = req("DB_NAME")
        db_user = req("DB_USER")
        db_password = req("DB_PASSWORD")
        key_path = req("JWT_PRIVATE_KEY_PATH")
        kid = req("JWT_KID")
        ids_raw = req("GOOGLE_CLIENT_IDS")
        ids = tuple(x.strip() for x in ids_raw.split(",") if x.strip())
        if ids_raw and not ids:
            problems.append("GOOGLE_CLIENT_IDS: нужен хотя бы один client id (через запятую)")

        kinds_raw = (env.get("SYNC_KINDS") or "analysis").strip()
        kinds = tuple(x.strip() for x in kinds_raw.split(",") if x.strip())
        if not kinds:
            problems.append("SYNC_KINDS: нужен хотя бы один вид данных")
        for k in kinds:
            if not _KIND_RE.match(k):
                problems.append(f"SYNC_KINDS: недопустимое имя {k!r} (a-z, 0-9, _; до 24 символов)")

        links_required = (env.get("LINKS_REQUIRED") or "any").strip()
        if links_required not in ("any", "all"):
            problems.append("LINKS_REQUIRED: допустимо только any или all")

        cfg = cls(
            app_env=app_env, db_host=db_host, db_port=opt_int("DB_PORT", 3306, 1, 65535), db_name=db_name,
            db_user=db_user, db_password=db_password, jwt_private_key_path=key_path, jwt_kid=kid,
            google_client_ids=ids, sync_kinds=kinds or ("analysis",),
            max_payload_bytes=opt_int("SYNC_MAX_PAYLOAD_BYTES", 256 * 1024),
            max_items_per_request=opt_int("SYNC_MAX_ITEMS_PER_REQUEST", 50),
            max_body_bytes=opt_int("SYNC_MAX_BODY_BYTES", 1024 * 1024),
            max_user_items=opt_int("SYNC_MAX_USER_ITEMS", 1000),
            max_user_bytes=opt_int("SYNC_MAX_USER_BYTES", 20 * 1024 * 1024),
            rate_ip_per_min=opt_int("RATE_IP_PER_MIN", 120),
            rate_auth_ip_per_min=opt_int("RATE_AUTH_IP_PER_MIN", 20),
            rate_sub_per_min=opt_int("RATE_SUB_PER_MIN", 120),
            db_pool_size=opt_int("DB_POOL_SIZE", 8, 1, 64),
            links_required=links_required,
            rate_link_challenge_per_min=opt_int("RATE_LINK_CHALLENGE_PER_MIN", 5),
            rate_link_verify_per_min=opt_int("RATE_LINK_VERIFY_PER_MIN", 5),
            rate_chesscom_per_min=opt_int("RATE_CHESSCOM_PER_MIN", 60),
        )
        if problems:
            raise ConfigError("Служба не запущена. Исправьте /etc/darkknight/auth.env:\n  - " + "\n  - ".join(problems))
        return cfg
