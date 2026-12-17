from __future__ import annotations

import math
import threading
import time
from collections import deque
from typing import Callable

from .errors import rate_limited


class SlidingWindowLimiter:
    """Лимит запросов «не больше N за окно» в памяти процесса. Работает в одном процессе (воркер один)."""

    def __init__(self, clock: Callable[[], float] = time.monotonic, max_keys: int = 50_000) -> None:
        self._clock = clock
        self._hits: dict[str, deque[float]] = {}
        self._lock = threading.Lock()
        self._max_keys = max_keys

    def check(self, key: str, limit: int, window: float = 60.0) -> None:
        """Учитывает запрос. Если лимит исчерпан, бросает ApiError 429 с retry_after."""
        now = self._clock()
        with self._lock:
            q = self._hits.get(key)
            if q is None:
                if len(self._hits) >= self._max_keys:
                    self._purge_locked(now, window)
                    if len(self._hits) >= self._max_keys:
                        self._hits.clear()  # аварийно: лучше забыть счётчики, чем упасть по памяти
                q = self._hits[key] = deque()
            cutoff = now - window
            while q and q[0] <= cutoff:
                q.popleft()
            if len(q) >= limit:
                raise rate_limited(math.ceil(q[0] + window - now))
            q.append(now)

    def _purge_locked(self, now: float, window: float) -> None:
        cutoff = now - window
        for k in [k for k, q in self._hits.items() if not q or q[-1] <= cutoff]:
            del self._hits[k]

    def purge(self, window: float = 60.0) -> None:
        with self._lock:
            self._purge_locked(self._clock(), window)

    def __len__(self) -> int:
        return len(self._hits)
