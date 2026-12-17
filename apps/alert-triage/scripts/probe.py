"""工具连通性自检：逐个验证只读数据源是否可用，输出每个工具的真实返回摘要。

用法：python scripts/probe.py
"""
from __future__ import annotations

import asyncio
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.config import get_settings  # noqa: E402
from app.context.tools import ToolBox  # noqa: E402


async def main() -> int:
    cfg = get_settings()
    tb = ToolBox(cfg)
    checks = [
        ("prometheus 基础", lambda: tb.prometheus_query("count(up)")),
        ("prometheus istio-mesh", lambda: tb.prometheus_query('count(up{job="istio-mesh"})')),
        ("prometheus 趋势", lambda: tb.prometheus_query_range("count(up)", minutes=30, name="target 总数")),
        ("k8s events(argocd)", lambda: tb.k8s_list_events(namespace="argocd", minutes=120, limit=5)),
        ("k8s pods(argocd)", lambda: tb.k8s_list_pods(namespace="argocd", limit=5)),
        ("elk 日志", lambda: tb.elk_search_logs(minutes=60, size=3)),
        ("elk 日志(按命名空间)", lambda: tb.elk_search_logs(namespace="argocd", minutes=180, size=3)),
        ("argocd 应用", lambda: tb.argocd_app_status()),
    ]
    ok = 0
    for name, fn in checks:
        try:
            out = await fn()
            if isinstance(out, dict):
                brief = {k: out[k] for k in ("count", "trend", "latest", "series_count") if k in out}
                summary = json.dumps(brief, ensure_ascii=False)
            elif isinstance(out, list):
                summary = f"{len(out)} 条" + (f" 首条={json.dumps(out[0], ensure_ascii=False)[:120]}" if out else "")
            else:
                summary = str(out)[:120]
            print(f"[OK]   {name}: {summary}")
            ok += 1
        except Exception as exc:  # noqa: BLE001
            print(f"[FAIL] {name}: {type(exc).__name__}: {str(exc)[:160]}")
    print(f"\n可用 {ok}/{len(checks)}")
    return 0 if ok == len(checks) else 1


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
