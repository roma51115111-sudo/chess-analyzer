"""Строгая ручная валидация входных данных. Тексты ошибок по-русски; введённые значения в них не попадают."""
from __future__ import annotations

import json
import re
import unicodedata
from datetime import datetime, timedelta, timezone
from typing import Any

from .errors import ApiError, validation_error

MAX_INT64 = 2**63 - 1


def _reject_constant(name: str) -> Any:
    raise ValueError("non-finite")


def parse_json_object(body: bytes) -> dict[str, Any]:
    if not body:
        raise validation_error("body", "Тело запроса пустое. Ожидается JSON-объект.")
    try:
        data = json.loads(body.decode("utf-8"), parse_constant=_reject_constant)
    except (UnicodeDecodeError, ValueError, RecursionError):
        raise validation_error("body", "Тело запроса должно быть корректным JSON.") from None
    if not isinstance(data, dict):
        raise validation_error("body", "Тело запроса должно быть JSON-объектом.")
    return data


def req_str(obj: dict[str, Any], name: str, min_len: int, max_len: int) -> str:
    v = obj.get(name)
    if not isinstance(v, str):
        raise validation_error(name, f"Поле «{name}» обязательно и должно быть строкой.")
    if not min_len <= len(v) <= max_len:
        raise validation_error(name, f"Поле «{name}»: длина от {min_len} до {max_len} символов.")
    return v


def check_item_key(key: Any, field: str) -> str:
    if not isinstance(key, str) or not 1 <= len(key) <= 255:
        raise validation_error(field, "Ключ записи: строка от 1 до 255 символов.")
    if any(unicodedata.category(ch) in ("Cc", "Cs") for ch in key):
        raise validation_error(field, "Ключ записи не должен содержать управляющих символов.")
    if key != key.strip():
        # MySQL (utf8mb4_bin, PAD SPACE) считает «a» и «a » одним ключом
        raise validation_error(field, "Ключ записи не должен начинаться или заканчиваться пробелом.")
    return key


def canonical_payload(payload: Any, field: str) -> str:
    """Канонический JSON-текст (ключи по алфавиту, без пробелов). Проверяет, что это объект."""
    if not isinstance(payload, dict):
        raise validation_error(field, "Содержимое записи должно быть JSON-объектом.")
    try:
        text = json.dumps(payload, ensure_ascii=False, separators=(",", ":"), sort_keys=True, allow_nan=False)
        text.encode("utf-8")
    except (ValueError, TypeError, RecursionError, UnicodeEncodeError):
        raise validation_error(field, "Содержимое записи содержит недопустимые данные.") from None
    return text


def parse_client_updated_at(value: Any, now: datetime, field: str) -> datetime | None:
    """ISO-8601 -> наивное UTC-время с точностью до миллисекунды. Дальше now+1 сутки поправляется до now."""
    if value is None:
        return None
    if not isinstance(value, str) or not 10 <= len(value) <= 40:
        raise validation_error(field, "Время должно быть строкой ISO-8601, например 2026-01-31T12:00:00Z.")
    try:
        dt = datetime.fromisoformat(value)
    except ValueError:
        raise validation_error(field, "Время должно быть в формате ISO-8601.") from None
    if dt.tzinfo is not None:
        dt = dt.astimezone(timezone.utc).replace(tzinfo=None)
    dt = dt.replace(microsecond=(dt.microsecond // 1000) * 1000)
    if dt.year < 2000:
        raise validation_error(field, "Время слишком старое.")
    if dt > now + timedelta(days=1):
        dt = now.replace(microsecond=(now.microsecond // 1000) * 1000)
    return dt


def query_int(q: dict[str, str], name: str, default: int, lo: int, hi: int) -> int:
    raw = q.get(name)
    if raw is None or raw == "":
        return default
    if not raw.isascii() or not raw.isdigit() or len(raw) > 19:
        raise validation_error(name, f"Параметр «{name}» должен быть целым числом.")
    v = int(raw)
    if not lo <= v <= hi:
        raise validation_error(name, f"Параметр «{name}»: допустимо от {lo} до {hi}.")
    return v


_EMAIL_FORBIDDEN = set(" \t\r\n")


def normalize_email(email: str) -> str:
    e = email.strip().lower()
    if (not 3 <= len(e) <= 254 or e.count("@") != 1 or e.startswith("@") or e.endswith("@")
            or any(ch in _EMAIL_FORBIDDEN or unicodedata.category(ch) == "Cc" for ch in e)):
        raise ApiError(401, "google_failed", "Google вернул недопустимый адрес почты.")
    return e


_CHESS_USERNAME_RE = re.compile(r"[a-z0-9_-]{3,25}")


def normalize_chess_username(value: str) -> str:
    """Ник в нижнем регистре. isascii до lower(): иначе, например, знак кельвина превратился бы в обычную «k»."""
    v = value.strip()
    if not v.isascii() or not _CHESS_USERNAME_RE.fullmatch(v.lower()):
        raise validation_error("username", "Ник: от 3 до 25 символов, латиница, цифры, «_» и «-».")
    return v.lower()
