"""端到端自测：造一条告警打到本机服务，打印研判结果并校验落库。

用法：
    python scripts/selftest.py                          # 默认 istio-mesh TargetDown
    python scripts/selftest.py --alertname NodeFilesystemAlmostOutOfSpace --namespace monitoring
    python scripts/selftest.py --dry                    # 只打印 payload，不发送
"""
from __future__ import annotations

import argparse
import json
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent


def payload(args: argparse.Namespace) -> dict:
    now = datetime.now(timezone.utc)
    return {
        "version": "4",
        "status": "firing",
        "receiver": "triage-local",
        "groupKey": "{}:selftest",
        "groupLabels": {"alertname": args.alertname},
        "commonLabels": {"alertname": args.alertname, "severity": args.severity},
        "commonAnnotations": {},
        "externalURL": "http://alertmanager.corp.local",
        "alerts": [
            {
                "status": "firing",
                "labels": {
                    "alertname": args.alertname,
                    "namespace": args.namespace,
                    "instance": args.instance,
                    "job": args.job,
                    "severity": args.severity,
                    "pod": args.pod,
                },
                "annotations": {
                    "summary": args.summary,
                    "description": "自测告警，由 scripts/selftest.py 注入",
                },
                "startsAt": (now - timedelta(minutes=args.age_min)).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "endsAt": (now + timedelta(hours=1)).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "generatorURL": "",
            }
        ],
    }


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--base", default="http://127.0.0.1:8095")
    p.add_argument("--alertname", default="TargetDown")
    p.add_argument("--namespace", default="argocd")
    p.add_argument("--instance", default="10.244.150.40:15020")
    p.add_argument("--job", default="istio-mesh")
    p.add_argument("--pod", default="argocd-server-7c9f5b6d9-x2k4l")
    p.add_argument("--severity", default="critical")
    p.add_argument("--summary", default="抓取目标 istio-mesh 掉线")
    p.add_argument("--age-min", type=int, default=10, help="告警已持续分钟数，用于绕过瞬态过滤")
    p.add_argument("--timeout", type=float, default=180.0)
    p.add_argument("--dry", action="store_true")
    args = p.parse_args()

    body = payload(args)
    if args.dry:
        print(json.dumps(body, ensure_ascii=False, indent=2))
        return 0

    with httpx.Client(base_url=args.base, timeout=args.timeout, trust_env=False) as client:
        t = time.time()
        resp = client.post("/webhook/alertmanager", json=body)
        cost = time.time() - t
        print(f"POST /webhook/alertmanager -> {resp.status_code}  ({cost:.1f}s)")
        if resp.status_code >= 400:
            print(resp.text[:800])
            return 1
        out = resp.json()

        results = out.get("results", [])
        fp = results[0]["fingerprint"] if results else ""
        dump = ROOT / "data" / f"selftest-{int(time.time())}.json"
        dump.parent.mkdir(parents=True, exist_ok=True)
        detail = client.get(f"/api/alerts/{fp}").json() if fp else {}
        dump.write_text(json.dumps({"webhook": out, "detail": detail}, ensure_ascii=False, indent=2), encoding="utf-8")

        print("\n=== 结果摘要 ===")
        for r in results:
            for k in ("fingerprint", "alertname", "namespace", "risk", "confidence", "noise", "suppressed", "summary"):
                print(f"{k:12}: {r.get(k)}")
        if detail:
            print(f"{'category':12}: {detail.get('category')}")
            print(f"{'root_cause':12}: {detail.get('root_cause')}")
            print(f"{'count':12}: {detail.get('count')}")
        print(f"\n完整结果已写入 {dump}")

        health = client.get("/healthz").json()
        print("health:", json.dumps(health, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
