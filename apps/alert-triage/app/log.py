"""统一日志：控制台 + 轮转文件。

对外暴露的 logger 兼容 loguru 风格的 `logger.info("x={}", v)` 调用，
内部转成 logging 的 %s 语义，避免调用点混用两种格式化语法。
"""
from __future__ import annotations

import logging
import sys
from logging.handlers import RotatingFileHandler
from typing import Any

from app.config import APP_DIR

_FMT = "%(asctime)s %(levelname)-7s %(name)s | %(message)s"


def setup(level: str = "INFO") -> logging.Logger:
    root = logging.getLogger("triage")
    if root.handlers:
        return root
    root.setLevel(level.upper())
    stream = logging.StreamHandler(sys.stdout)
    stream.setFormatter(logging.Formatter(_FMT))
    root.addHandler(stream)

    logs = APP_DIR / "logs"
    logs.mkdir(parents=True, exist_ok=True)
    fileh = RotatingFileHandler(logs / "triage.log", maxBytes=10 * 1024 * 1024, backupCount=7, encoding="utf-8")
    fileh.setFormatter(logging.Formatter(_FMT))
    root.addHandler(fileh)
    return root


class _CompatLogger:
    """loguru 风格适配：{} 占位符。"""

    def __init__(self, base: logging.Logger):
        self._base = base

    @staticmethod
    def _merge(msg: str, args: tuple[Any, ...]) -> str:
        if not args:
            return msg
        try:
            return msg.format(*args)
        except Exception:  # noqa: BLE001
            return msg + " | " + " ".join(str(a) for a in args)

    def debug(self, msg: str, *args: Any, **kw: Any) -> None:
        self._base.debug(self._merge(msg, args), **_pick(kw))

    def info(self, msg: str, *args: Any, **kw: Any) -> None:
        self._base.info(self._merge(msg, args), **_pick(kw))

    def warning(self, msg: str, *args: Any, **kw: Any) -> None:
        self._base.warning(self._merge(msg, args), **_pick(kw))

    def error(self, msg: str, *args: Any, **kw: Any) -> None:
        self._base.error(self._merge(msg, args), **_pick(kw))

    def exception(self, msg: str, *args: Any, **kw: Any) -> None:
        kw.setdefault("exc_info", True)
        self._base.error(self._merge(msg, args), **_pick(kw))

    def critical(self, msg: str, *args: Any, **kw: Any) -> None:
        self._base.critical(self._merge(msg, args), **_pick(kw))


def _pick(kw: dict[str, Any]) -> dict[str, Any]:
    keep = ("exc_info", "stack_info", "stacklevel", "extra")
    return {k: v for k, v in kw.items() if k in keep}


logger = _CompatLogger(setup())
