#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
让集群里的可观测配置与仓库清单完全一致（消除"仓库 vs 集群"漂移），并做语法校验。

流程：备份现有 CM → 用清单里的 CM data 覆盖集群 → promtool / amtool 校验 →
reload Prometheus / Alertmanager、重启 Loki。

  python3 52-sync-manifests.py check    # 只解析清单 + 打印将要覆盖的 CM
  python3 52-sync-manifests.py apply
"""
import json
import subprocess
import sys
import time

NS = "monitoring"
FILES = [
    "/root/manifests/monitoring/30-prometheus.yaml",
    "/root/manifests/monitoring/31-corp-rules.yaml",
    "/root/manifests/monitoring/40-alertmanager.yaml",
    "/root/manifests/monitoring/51-grafana.yaml",
    "/root/manifests/monitoring/61-loki.yaml",
]
# 只同步这些 CM；grafana-datasource 只补 thanos.yaml，不能整份覆盖（集群里还有 tempo.yaml）
TARGETS = {"prometheus-config", "prometheus-rules", "alertmanager-config",
           "loki-config", "loki-rules"}
PARTIAL = {"grafana-datasource": ["thanos.yaml"]}


def run(args, check=True, inp=None):
    p = subprocess.run(args, text=True, input=inp,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and p.returncode != 0:
        print(p.stdout + p.stderr)
        raise SystemExit("FAILED: " + " ".join(args))
    return p.stdout


def load_docs():
    import yaml
    docs = []
    for f in FILES:
        with open(f, encoding="utf-8") as fh:
            for d in yaml.safe_load_all(fh):
                if d:
                    docs.append((f, d))
    return docs


def collect():
    out = {}
    for f, d in load_docs():
        if d.get("kind") != "ConfigMap":
            continue
        name = d["metadata"]["name"]
        if name in TARGETS:
            out[name] = d.get("data", {})
        elif name in PARTIAL:
            out[name] = {k: d["data"][k] for k in PARTIAL[name] if k in d["data"]}
    return out


def check():
    data = collect()
    for name, kv in data.items():
        print("  %-20s keys=%s" % (name, ",".join(kv)))
    # promtool / amtool 用 stdin 校验（探针容器里没有这些二进制，但 prometheus/alertmanager 镜像里有）
    print(run(["kubectl", "-n", NS, "exec", "-i", "-c", "prometheus", "deploy/prometheus",
               "--", "promtool", "check", "config", "/dev/stdin"], inp=data["prometheus-config"]["prometheus.yml"]))
    print(run(["kubectl", "-n", NS, "exec", "-i", "-c", "prometheus", "deploy/prometheus",
               "--", "promtool", "check", "rules", "/dev/stdin"], inp=data["prometheus-rules"]["corp-rules.yml"]))
    print(run(["kubectl", "-n", NS, "exec", "-i", "deploy/alertmanager",
               "--", "amtool", "check-config", "/dev/stdin"], inp=data["alertmanager-config"]["alertmanager.yml"]))


def apply():
    data = collect()
    for name, kv in data.items():
        live = json.loads(run(["kubectl", "-n", NS, "get", "cm", name, "-o", "json"]))["data"]
        with open("/root/cm-backup-%s-%s.yaml" % (name, time.strftime("%H%M%S")), "w") as fh:
            json.dump(live, fh, ensure_ascii=False)
        run(["kubectl", "-n", NS, "patch", "cm", name, "--type", "merge",
             "-p", json.dumps({"data": kv})])
        print("  已覆盖 %s（%d 个 key）" % (name, len(kv)))

    print("等 kubelet 同步 70s ...")
    time.sleep(70)
    run(["kubectl", "-n", NS, "exec", "deploy/prometheus", "-c", "prometheus", "--",
         "wget", "-qO-", "--post-data=", "http://localhost:9090/-/reload"], check=False)
    run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
         "wget", "-qO-", "--post-data=", "http://localhost:9093/-/reload"], check=False)
    print("重启 Loki（配置在启动时读取）")
    run(["kubectl", "-n", NS, "rollout", "restart", "deploy/loki"])
    run(["kubectl", "-n", NS, "rollout", "status", "deploy/loki", "--timeout=180s"])
    time.sleep(15)

    print("== 校验")
    st = run(["kubectl", "-n", NS, "exec", "deploy/alertmanager", "--",
              "wget", "-qO-", "http://localhost:9093/api/v2/status"], check=False)
    print("  AM 路由 Watchdog 出现次数:", st.count("Watchdog"))
    out = run(["kubectl", "-n", NS, "exec", "-c", "prometheus", "deploy/prometheus", "--",
               "wget", "-qO-", "http://localhost:9090/api/v1/rules"])
    groups = json.loads(out)["data"]["groups"]
    print("  Prometheus 组数:", len(groups), " 规则数:", sum(len(g["rules"]) for g in groups))
    print("  Loki 规则:", run(["kubectl", "-n", NS, "exec", "deploy/loki", "--",
                               "wget", "-qO-", "http://localhost:3100/loki/api/v1/rules"],
                              check=False).count("alert:"))


if __name__ == "__main__":
    (apply if len(sys.argv) > 1 and sys.argv[1] == "apply" else check)()