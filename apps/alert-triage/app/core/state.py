"""Redis 状态层：fingerprint 聚合、去重、抖动统计、冷却窗口、结论缓存、根因窗口。

设计要点：
- 所有 key 带统一前缀，避免和 argocd-redis 之类混用（虽然是独立实例，仍然显式隔离）。
- 时间窗全部由配置驱动，不写死数字。
- 抖动（flap）= 同一 fingerprint 在窗口内 firing/resolved 翻转次数达到阈值；
  瞬态（transient）= 单次持续时长小于阈值。两者都在调模型之前判掉，省算力。
"""
from __future__ import annotations

import json
import time
from typing import Any

import redis.asyncio as aioredis

from app.config import Settings
from app.models import Alert, TriageResult


class StateStore:
    def __init__(self, cfg: Settings):
        self.cfg = cfg
        self.p = cfg.redis_prefix
        auth = cfg.redis_password or None
        self.r = aioredis.Redis(
            host=cfg.redis_host,
            port=cfg.redis_port,
            password=auth,
            db=cfg.redis_db,
            decode_responses=True,
            socket_timeout=3,
            socket_connect_timeout=3,
            health_check_interval=30,
        )

    async def close(self) -> None:
        await self.r.aclose()

    async def ping(self) -> bool:
        try:
            return bool(await self.r.ping())
        except Exception:  # noqa: BLE001
            return False

    # ---------------- 去重 ----------------
    async def claim(self, fp: str) -> bool:
        """首次见到该 fingerprint 返回 True；窗口内重复返回 False（SET NX EX）。"""
        return bool(await self.r.set(f"{self.p}dedup:{fp}", "1", nx=True, ex=self.cfg.dedup_ttl))

    async def duplicate_info(self, fp: str) -> dict[str, Any]:
        ttl = await self.r.ttl(f"{self.p}dedup:{fp}")
        count = await self.r.hget(f"{self.p}obj:{fp}", "count")
        return {"duplicate": ttl > 0, "ttl": max(ttl, 0), "seen_count": int(count or 1)}

    async def touch_object(self, fp: str, fields: dict[str, str]) -> int:
        key = f"{self.p}obj:{fp}"
        await self.r.hset(key, mapping=fields)
        await self.r.expire(key, self.cfg.dedup_ttl * 2)
        return int(await self.r.hincrby(key, "count", 1))

    # ---------------- 抖动 / 状态迁移 ----------------
    async def record_state(self, fp: str, state: str) -> int:
        """记录状态迁移次数，返回窗口内翻转数。"""
        key = f"{self.p}flap:{fp}:{state}"
        await self.r.incr(key)
        await self.r.expire(key, self.cfg.flap_window)
        firing = int(await self.r.get(f"{self.p}flap:{fp}:firing") or 0)
        resolved = int(await self.r.get(f"{self.p}flap:{fp}:resolved") or 0)
        return min(firing, resolved) * 2 + abs(firing - resolved)

    async def is_flapping(self, fp: str) -> tuple[bool, int]:
        firing = int(await self.r.get(f"{self.p}flap:{fp}:firing") or 0)
        resolved = int(await self.r.get(f"{self.p}flap:{fp}:resolved") or 0)
        flips = min(firing, resolved) * 2
        return flips >= self.cfg.flap_threshold, flips

    # ---------------- 聚合 ----------------
    async def aggregate(self, alertname: str, namespace: str) -> int:
        key = f"{self.p}agg:{alertname}:{namespace}"
        n = await self.r.incr(key)
        if n == 1:
            await self.r.expire(key, self.cfg.aggregate_window)
        return int(n)

    # ---------------- 冷却 ----------------
    async def in_cooldown(self, fp: str) -> int:
        ttl = await self.r.ttl(f"{self.p}cool:{fp}")
        return max(ttl, 0)

    async def start_cooldown(self, fp: str) -> None:
        await self.r.set(f"{self.p}cool:{fp}", "1", ex=self.cfg.cooldown_sec)

    # ---------------- 根因窗口 ----------------
    async def open_root_window(self, alertname: str) -> None:
        await self.r.set(f"{self.p}root", alertname, ex=self.cfg.root_window_sec)

    async def root_window(self) -> tuple[bool, str]:
        val = await self.r.get(f"{self.p}root")
        return (val is not None, val or "")

    # ---------------- 结论缓存 ----------------
    async def cache_result(self, res: TriageResult, ttl: int = 900) -> None:
        await self.r.set(f"{self.p}verdict:{res.fingerprint}", res.model_dump_json(), ex=ttl)
        await self.r.lpush(f"{self.p}recent", res.model_dump_json())
        await self.r.ltrim(f"{self.p}recent", 0, 199)

    async def cached_result(self, fp: str) -> dict[str, Any] | None:
        raw = await self.r.get(f"{self.p}verdict:{fp}")
        return json.loads(raw) if raw else None

    async def recent(self, limit: int = 20) -> list[dict[str, Any]]:
        items = await self.r.lrange(f"{self.p}recent", 0, max(limit - 1, 0))
        return [json.loads(i) for i in items]

    # ---------------- 统计 ----------------
    async def bump(self, name: str) -> None:
        key = f"{self.p}stat:{name}"
        await self.r.incr(key)

    async def stats(self) -> dict[str, int]:
        out: dict[str, int] = {}
        async for key in self.r.scan_iter(f"{self.p}stat:*"):
            out[key.rsplit(":", 1)[-1]] = int(await self.r.get(key) or 0)
        return out

    # ---------------- 审批（高危工具） ----------------
    async def create_approval(self, approval_id: str, payload: dict[str, Any], ttl: int = 1800) -> None:
        await self.r.set(f"{self.p}appr:{approval_id}", json.dumps(payload, ensure_ascii=False), ex=ttl)

    async def get_approval(self, approval_id: str) -> dict[str, Any] | None:
        raw = await self.r.get(f"{self.p}appr:{approval_id}")
        return json.loads(raw) if raw else None

    async def consume_approval(self, approval_id: str) -> dict[str, Any] | None:
        raw = await self.r.get(f"{self.p}appr:{approval_id}")
        if raw:
            await self.r.delete(f"{self.p}appr:{approval_id}")
            return json.loads(raw)
        return None


class TransientDetector:
    """瞬态判断：告警持续时间太短，本身不构成需要人介入的事件。

    两个必须知道的前提（2026-12-17 修正）：
    1. 判定用的是「收到时的 duration = now - startsAt」，而 Alertmanager 的
       旁路路由 group_wait 只有 10s，所以首次投递过来的告警 duration 天然只有
       十几秒。阈值一旦高于 group_wait，等于把所有首次告警都判成瞬态 —— 实际
       就漏掉了 BlackboxExporterDown 这类 critical。
    2. 所以：critical 一律不按瞬态处理（漏报代价远大于省一次模型调用）；
       阈值 <= 0 表示关闭该过滤器，重复上报交给 dedup + cooldown 兜。
    """

    def __init__(self, threshold_sec: int):
        self.threshold = threshold_sec

    def is_transient(self, alert: Alert) -> tuple[bool, int | None]:
        dur = alert.duration_sec()
        if dur is None:
            # 没有 startsAt 时用「刚收到」保守判断，不直接当瞬态
            return False, None
        if self.threshold <= 0:
            return False, dur
        if str(alert.severity).lower() == "critical":
            return False, dur
        return dur < self.threshold, dur


def now_ts() -> float:
    return time.time()
