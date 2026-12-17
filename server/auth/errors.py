from __future__ import annotations

from typing import Any


class ApiError(Exception):
    """Ошибка API: HTTP-статус, машинный код и сообщение для человека (по-русски)."""

    def __init__(self, status: int, code: str, message: str, *, field: str | None = None,
                 retry_after: int | None = None) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message
        self.field = field
        self.retry_after = retry_after

    def body(self) -> dict[str, Any]:
        err: dict[str, Any] = {"code": self.code, "message": self.message}
        if self.field is not None:
            err["field"] = self.field
        if self.retry_after is not None:
            err["retry_after"] = self.retry_after
        return {"error": err}


def invalid_token() -> ApiError:
    return ApiError(401, "invalid_token", "Сессия недействительна или истекла. Войдите снова.")


def unauthorized() -> ApiError:
    return ApiError(401, "unauthorized", "Нужно войти в аккаунт.")


def google_failed(message: str = "Не удалось подтвердить вход через Google. Попробуйте ещё раз.") -> ApiError:
    return ApiError(401, "google_failed", message)


def validation_error(field: str, message: str) -> ApiError:
    return ApiError(422, "validation_error", message, field=field)


def payload_too_large(message: str) -> ApiError:
    return ApiError(413, "payload_too_large", message)


def quota_exceeded(message: str) -> ApiError:
    return ApiError(413, "quota_exceeded", message)


def rate_limited(retry_after: int) -> ApiError:
    retry_after = max(1, int(retry_after))
    return ApiError(429, "rate_limited", f"Слишком много запросов. Повторите через {retry_after} с.",
                    retry_after=retry_after)


def internal() -> ApiError:
    return ApiError(500, "internal", "Внутренняя ошибка сервера. Попробуйте позже.")


def not_found() -> ApiError:
    return ApiError(404, "not_found", "Такого адреса нет.")


def method_not_allowed() -> ApiError:
    return ApiError(405, "method_not_allowed", "Этот метод здесь не поддерживается.")


def upstream_unavailable() -> ApiError:
    return ApiError(502, "upstream_unavailable", "Шахматный сервис сейчас не отвечает. Попробуйте позже.")


def player_not_found() -> ApiError:
    return ApiError(404, "player_not_found", "Игрок с таким ником на chess.com не найден.", field="username")


def code_not_found(message: str) -> ApiError:
    return ApiError(422, "code_not_found", message)


def provider_already_linked() -> ApiError:
    return ApiError(409, "provider_already_linked",
                    "На этой платформе у вас уже привязан другой аккаунт. Сначала отвяжите его.")


def link_conflict() -> ApiError:
    return ApiError(409, "link_conflict", "Этот шахматный аккаунт уже привязан к другому пользователю.")


def link_locked(retry_after: int, message: str) -> ApiError:
    return ApiError(423, "link_locked", message, retry_after=max(1, int(retry_after)))
