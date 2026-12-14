#!/usr/bin/env python3
"""审计：所有注入 sidecar 的 Pod，其 NetworkPolicy 是否放通 Prometheus 抓 15020

判断逻辑（与 kube 的并集语义一致）：
  1. Pod 有 istio-proxy 容器 → 才会有 15020
  2. 命名空间内没有任何 NetworkPolicy 选中它 → 不受限，可抓
  3. 有策略选中它 → 只要有「任意一条」策略允许 monitoring 命名空间访问 15020 即可
"""
import json
import subprocess

METRICS_PORTS = {15020, 15090, 15021}
MONITORING_LABEL = {"kubernetes.io/metadata.name": "monitoring"}


def kget(*args):
    out = subprocess.run(["kubectl", "get", *args, "-o", "json"],
                         capture_output=True, text=True)
    return json.loads(out.stdout) if out.stdout.strip() else {"items": []}


def match_labels(selector, labels):
    for k, v in (selector or {}).items():
        if labels.get(k) != v:
            return False
    return True


def match_expr(expr, labels):
    key, op, vals = expr["key"], expr["operator"], expr.get("values", [])
    if op == "In":
        return labels.get(key) in vals
    if op == "NotIn":
        return labels.get(key) not in vals
    if op == "Exists":
        return key in labels
    if op == "DoesNotExist":
        return key not in labels
    return True


def selects(policy, pod):
    sel = policy["spec"].get("podSelector", {})
    labels = pod["metadata"].get("labels", {}) or {}
    if not match_labels(sel.get("matchLabels"), labels):
        return False
    return all(match_expr(e, labels) for e in sel.get("matchExpressions", []))


def peer_allows_monitoring(peer):
    ns = peer.get("namespaceSelector")
    if ns is not None:
        if not ns.get("matchLabels") and not ns.get("matchExpressions"):
            return True                      # 空 selector = 所有命名空间
        if match_labels(ns.get("matchLabels"), MONITORING_LABEL):
            return True
    ipb = peer.get("ipBlock")
    if ipb and ipb.get("cidr", "").startswith("10.244."):
        return True
    return False


def policy_allows_metrics(policy):
    for rule in policy["spec"].get("ingress", []) or []:
        ports = rule.get("ports")
        if ports:
            allowed = {p.get("port") for p in ports if p.get("protocol", "TCP") == "TCP"}
            if not (allowed & METRICS_PORTS):
                continue
        else:
            allowed = METRICS_PORTS          # 没写 ports = 所有端口
        peers = rule.get("from")
        if not peers:
            return True                      # 没写 from = 所有来源
        if any(peer_allows_monitoring(p) for p in peers):
            return True
    return False


pods = kget("pods", "-A")["items"]
pols = kget("networkpolicy", "-A")["items"]
by_ns = {}
for p in pols:
    by_ns.setdefault(p["metadata"]["namespace"], []).append(p)

print(f"{'命名空间':<22}{'Pod':<46}{'策略数':<7}{'放通15020':<10}结论")
print("-" * 110)
risky, ok, free = [], 0, 0
for pod in pods:
    names = [c["name"] for c in pod["spec"]["containers"]]
    if "istio-proxy" not in names:
        continue
    if pod["status"].get("phase") != "Running":
        continue
    ns = pod["metadata"]["namespace"]
    sel = [p for p in by_ns.get(ns, []) if selects(p, pod)]
    if not sel:
        free += 1
        continue
    good = any(policy_allows_metrics(p) for p in sel)
    if good:
        ok += 1
    else:
        risky.append((ns, pod["metadata"]["name"], [p["metadata"]["name"] for p in sel]))
        print(f"{ns:<22}{pod['metadata']['name']:<46}{len(sel):<7}{'否':<10}⚠ 会被丢包 → TargetDown")

print("-" * 110)
print(f"已放通: {ok}   无策略(不受限): {free}   有风险: {len(risky)}")