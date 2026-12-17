"""Redis 降级适配器。

告警链路优先：Redis 不可用时业务必须继续跑，只是退化为「不去重、不聚合、不缓存」。
所有失败都吞掉并记 warning，绝不向上抛。
"""
from __future__ import annotations

import functools
from typing import Any, Callable

from app.log import logger


def _safe(default: Any) -> Callable:
    def deco(fn):
        @functools.wraps(fn)
        async def wrapper(*args, **kwargs):
            try:
                return await fn(*args, **kwargs)
            except Exception as exc:  # noqa: BLE001
                logger.warning("Redis 降级 {}: {}", fn.__name__, str(exc)[:120])
                return default() if callable(default) else default

        return wrapper

    return deco


class SafeState:
    """把 StateStore 包一层容错；接口保持完全一致。"""

    def __init__(self, inner):
        self._inner = inner
        self._down = False

    def __getattr__(self, item: str):
        attr = getattr(self._inner, item)
        if not callable(attr):
            return attr

        @functools.wraps(attr)
        async def call(*args, **kwargs):
            try:
                return await attr(*args, **kwargs)
            except Exception as exc:  # noqa: BLE001
                if not self._down:
                    self._down = True
                    logger.error("Redis 不可用，已降级为无状态模式: {}", str(exc)[:140])
                return self._default(item)

        return call

    @staticmethod
    def _default(name: str) -> Any:
        return {
            "claim": True,            # 当作首次，照常研判
            "duplicate_info": {},
            "touch_object": 1,
            "record_state": 0,
            "is_flapping": (False, 0),
            "aggregate": 1,
            "in_cooldown": 0,
            "start_cooldown": None,
            "open_root_window": None,
            "root_window": (False, ""),
            "cache_result": None,
            "cached_result": None,
            "recent": [],
            "bump": None,
            "stats": {},
        }.get(name)

    async def ping(self) -> bool:
        try:
            return await self._inner.ping()
        except Exception:  # noqa: BLE001
            return False

    async def close(self) -> None:
        try:
            await self._inner.close()
        except Exception:  # noqa: BLE001
            pass
