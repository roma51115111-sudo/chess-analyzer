from __future__ import annotations

import json
import time
from typing import Any, Callable

from .accounts import to_utc_naive
from .config import Config
from .errors import payload_too_large, quota_exceeded, validation_error
from .store import ItemIn, QuotaExceeded, Store, SyncLimits, User
from .validation import (canonical_payload, check_item_key, parse_client_updated_at, query_int, req_str)


class SyncService:
    def __init__(self, cfg: Config, store: Store, clock: Callable[[], float] = time.time) -> None:
        self.cfg = cfg
        self.store = store
        self.clock = clock

    def _kind(self, raw: Any, field: str = "kind") -> str:
        if not isinstance(raw, str) or raw not in self.cfg.sync_kinds:
            raise validation_error(field, "Неизвестный вид данных.")
        return raw

    def get_items(self, user: User, query: dict[str, str]) -> dict:
        kind = self._kind(query.get("kind"))
        after = query_int(query, "after", 0, 0, 2**63 - 1)
        limit = query_int(query, "limit", 100, 1, 200)
        items, has_more = self.store.list_items(user.id, kind, after, limit)
        return {
            "items": [{"key": it.key, "payload": json.loads(it.payload), "rev": it.rev} for it in items],
            "next_after": items[-1].rev if items else after,
            "has_more": has_more,
        }

    def put_items(self, user: User, body: dict[str, Any]) -> dict:
        kind = self._kind(body.get("kind"))
        raw_items = body.get("items")
        if not isinstance(raw_items, list):
            raise validation_error("items", "Поле «items» обязательно и должно быть списком.")
        if len(raw_items) > self.cfg.max_items_per_request:
            raise payload_too_large(f"За один запрос можно отправить не больше {self.cfg.max_items_per_request} записей.")
        now = to_utc_naive(self.clock())
        seen: set[str] = set()
        items: list[ItemIn] = []
        for i, raw in enumerate(raw_items):
            f = f"items[{i}]"
            if not isinstance(raw, dict):
                raise validation_error(f, "Запись должна быть JSON-объектом.")
            key = check_item_key(raw.get("key"), f"{f}.key")
            if key in seen:
                raise validation_error(f"{f}.key", "Ключи записей в одном запросе не должны повторяться.")
            seen.add(key)
            text = canonical_payload(raw.get("payload"), f"{f}.payload")
            if len(text.encode("utf-8")) > self.cfg.max_payload_bytes:
                raise payload_too_large(
                    f"Запись слишком большая: не больше {self.cfg.max_payload_bytes // 1024} КБ.")
            cua = parse_client_updated_at(raw.get("client_updated_at"), now, f"{f}.client_updated_at")
            items.append(ItemIn(key, text, cua))
        try:
            res = self.store.put_items(user.id, kind, items, now,
                                       SyncLimits(self.cfg.max_user_items, self.cfg.max_user_bytes))
        except QuotaExceeded as e:
            if e.reason == "items":
                raise quota_exceeded(
                    f"Достигнут лимит: не больше {self.cfg.max_user_items} записей на аккаунт.") from None
            raise quota_exceeded(
                f"Достигнут лимит объёма: не больше {self.cfg.max_user_bytes // (1024 * 1024)} МБ на аккаунт.") from None
        return {"accepted": res.accepted, "skipped": res.skipped, "rev": res.rev}

    def status(self, user: User) -> dict:
        count, total = self.store.status(user.id)
        return {"items": count, "bytes": total, "limit_items": self.cfg.max_user_items,
                "limit_bytes": self.cfg.max_user_bytes}
