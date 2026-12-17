#!/usr/bin/env python3
"""清理告警研判服务的 Redis 状态（去重 / 冷却 / 抖动 / 聚合 / 结论缓存）。

用途：告警在 AM 页面上看得到、但研判服务因为"去重复用上次结论""瞬态""冷却"
之类原因没有推送时，把对应指纹的状态清掉，让下一条上报重新走完整研判。

用法（在 apps/alert-triage 目录下执行）：
  python scripts/clear_state.py --list                      # 只读：列出当前所有状态 + 对应告警名
  python scripts/clear_state.py --alertname TargetDown      # 按告警名清
  python scripts/clear_state.py --fp cd318e6e6433f455       # 按指纹清（支持前缀）
  python scripts/clear_state.py --all --yes                 # 清全部 triage:* 状态键
  python scripts/clear_state.py --alertname TargetDown --yes # 不加 --yes 只做预览

注意：
- 只清 Redis 状态键（triage:*），不动 SQLite 历史（data/triage.db）与结论记录。
- 清完不等于会立刻重推：Alertmanager 按自己的 repeat_interval(4h) 才重发，
  想马上看到研判结果见 docs/40-可观测/alertmanager/03-使用/告警研判服务-使用.md §6-7。
"""
from __future__ import annotations

import argparse
import sqlite3
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.config import get_settings  # noqa: E402

KINDS = ("dedup", "cool", "flap", "agg", "obj", "verdict")


def db_map(app_dir: Path) -> dict[str, dict[str, str]]:
    """fingerprint -> {alertname, severity, namespace}，用来把看不见的 fp 变成人话。"""
    out: dict[str, dict[str, str]] = {}
    db = app_dir / "data" / "triage.db"
    if not db.exists():
        return out
    conn = sqlite3.connect(db)
    for fp, name, sev, ns, count, last in conn.execute(
        "select fingerprint, alertname, severity, namespace, count, last_seen from alerts"
    ):
        out[fp] = {"alertname": name or "", "severity": sev or "", "namespace": ns or "",
                   "count": str(count), "last": (last or "")[:19]}
    conn.close()
    return out


def scan(conn, pattern: str) -> list[str]:
    return [k for k in conn.scan_iter(pattern, count=500)]


def main() -> int:
    p = argparse.ArgumentParser(description="清理告警研判服务的 Redis 状态")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--list", action="store_true", help="只读列出状态")
    g.add_argument("--alertname", help="按 alertname 清理")
    g.add_argument("--fp", help="按指纹清理（支持前缀，如 4 位以上）")
    g.add_argument("--all", action="store_true", help="清理全部 triage:* 状态键")
    p.add_argument("--yes", action="store_true", help="真正执行删除（不加只预览）")
    p.add_argument("--keep-stat", action="store_true", default=True,
                   help="保留 stat:* 计数（默认保留）")
    args = p.parse_args()

    import redis

    cfg = get_settings()
    auth = cfg.redis_password or None
    r = redis.Redis(host=cfg.redis_host, port=cfg.redis_port, password=auth,
                    db=cfg.redis_db, decode_responses=True)
    try:
        r.ping()
    except Exception as exc:  # noqa: BLE001
        print(f"[x] 连不上 Redis {cfg.redis_host}:{cfg.redis_port} -> {exc}", file=sys.stderr)
        return 2

    app_dir = Path(__file__).resolve().parent.parent
    meta = db_map(app_dir)
    prefix = cfg.redis_prefix

    # 收集候选：只收集「状态类」键，recent/root/stat/appr 不动
    candidates: dict[str, list[str]] = {}
    for kind in KINDS:
        candidates[kind] = scan(r, f"{prefix}{kind}:*")

    def resolve_fp(key: str, kind: str) -> str:
        # triage:dedup:<fp> / triage:cool:<fp> / triage:flap:<fp>:firing / triage:agg:<alertname>:<ns>
        parts = key.split(":")
        return parts[2] if kind in ("dedup", "cool", "obj", "verdict") else (parts[2] if kind == "agg" else parts[2])

    def describe(key: str, kind: str) -> str:
        fp = resolve_fp(key, kind)
        if kind == "agg":
            return f"{kind:8} {fp} / {':'.join(key.split(':')[3:])}"
        m = meta.get(fp, {})
        name = m.get("alertname", "?")
        sev = m.get("severity", "")
        n = m.get("count", "")
        return f"{kind:8} {fp}  {name}({sev}) x{n}"

    if args.list:
        total = 0
        for kind in KINDS:
            if not candidates[kind]:
                continue
            print(f"\n== {kind} ({len(candidates[kind])}) ==")
            for k in sorted(candidates[kind]):
                ttl = r.ttl(k)
                print(f"  {describe(k, kind):60} ttl={ttl}s")
                total += 1
        print(f"\n共 {total} 个状态键；stat={ {k.split(':')[1]+':'+k.split(':')[2]: r.get(k) for k in scan(r, prefix + 'stat:*')} }")
        return 0

    # 选目标
    targets: list[str] = []
    if args.all:
        for kind in KINDS:
            targets += candidates[kind]
    elif args.fp:
        want = args.fp.lower()
        matched = {fp for fp in meta if fp.startswith(want)} | {want}
        for kind in KINDS:
            for k in candidates[kind]:
                if resolve_fp(k, kind) in matched:
                    targets.append(k)
        if not targets:
            print(f"[!] 没有匹配到指纹 {args.fp} 的状态键（--list 看看实际 fp）")
            return 1
    else:
        names = {fp for fp, m in meta.items() if m["alertname"] == args.alertname}
        if not names:
            print(f"[!] 数据库里没有 alertname={args.alertname} 的记录（--list 查已缓存的）")
            return 1
        for kind in KINDS:
            for k in candidates[kind]:
                if resolve_fp(k, kind) in names:
                    targets.append(k)
        if not targets:
            print(f"[!] {args.alertname} 有历史记录，但当前没有残留状态键（已清理或已过期）")
            return 0

    print(f"将清理 {len(targets)} 个键：")
    for k in targets:
        kind = k.split(":")[1]
        print(f"  - {describe(k, kind)}")

    if not args.yes:
        print("\n[预览] 没加 --yes，未执行。确认无误后加 --yes 重跑。")
        return 0

    n = 0
    for k in targets:
        n += r.delete(k)
    print(f"\n[ok] 已删除 {n} 个键。")
    print("提示：Alertmanager 不会因为清理而立刻重发；要么等 repeat_interval(4h)，"
          "要么按使用手册 §6-7 临时缩短 repeat_interval 触发一轮。")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
