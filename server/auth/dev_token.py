"""Только для разработки (APP_ENV=dev): выдаёт токены для заранее заданного тестового пользователя
напрямую, минуя Google. В prod (APP_ENV=prod) отказывается работать.

    cd /opt/darkknight-auth/app
    sudo -u dkauth bash -c 'set -a; . /etc/darkknight/auth.env; set +a; APP_ENV=dev /opt/darkknight-auth/venv/bin/python -m auth.dev_token'
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

from .accounts import AccountService, to_utc_naive
from .config import Config, ConfigError
from .google_verify import GoogleIdentity, GoogleVerifier, GoogleVerifyError
from .ratelimit import SlidingWindowLimiter  # noqa: F401  (проверка, что пакет импортируется целиком)
from .store_mysql import MySQLStore
from .tokens import AccessTokenSigner


class _NoGoogle(GoogleVerifier):
    def verify(self, id_token: str) -> GoogleIdentity:
        raise GoogleVerifyError("disabled")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Dev-токены для тестового пользователя (только APP_ENV=dev)")
    ap.add_argument("--user", type=int, default=1, choices=range(1, 6),
                    help="номер тестового пользователя 1..5 (для проверки изоляции данных)")
    args = ap.parse_args(argv)
    try:
        cfg = Config.from_env(os.environ)
    except ConfigError as e:
        print(e, file=sys.stderr)
        return 1
    if not cfg.is_dev:
        print("Отказ: dev-токены доступны только при APP_ENV=dev.", file=sys.stderr)
        return 1
    store = MySQLStore(cfg.db_host, cfg.db_port, cfg.db_user, cfg.db_password, cfg.db_name, 2)
    signer = AccessTokenSigner.from_pem_file(cfg.jwt_private_key_path, cfg.jwt_kid, cfg.access_ttl_seconds)
    accounts = AccountService(cfg, store, signer, _NoGoogle())
    sub = f"dev-test-sub-{args.user:04d}"
    user = store.login_google(sub, f"dev-test-{args.user}@darkknight.invalid", to_utc_naive(time.time()))
    print(json.dumps(accounts.issue_session(user), ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
