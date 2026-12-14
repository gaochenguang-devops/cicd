#!/usr/bin/env python3
"""
给 otel-demo 的三个业务 Deployment 注入 OTel Collector sidecar。

为什么用 python 改 Deployment 而不是写完整 yaml：
  这份 Deployment 是历史 apply 出来的，字段很多（探针、sidecar 注入标签、istio 注解），
  手写整份 yaml 容易漏字段、把 istio 注入搞丢。改成「读出现状 → 插入一个容器 → apply」最稳。

做三件事（幂等，可重复跑）：
  1. 加 volume otel-sidecar-config（引用 ConfigMap）
  2. 加容器 otel-collector（镜像来自 Harbor，只监听 127.0.0.1:4317/4318）
  3. 把应用容器的 OTEL_EXPORTER_OTLP_ENDPOINT 改成 127.0.0.1 —— 从此不再直连 DaemonSet
"""
import json
import subprocess
import sys

NS = "otel-demo"
SIDECAR = "otel-collector"
IMAGE = "harbor.corp.local/library/otel-collector-contrib:0.160.0"

# 每个服务 app 容器的名字 + 新 endpoint（Go 的 otlptracegrpc 不能带 http://，Java/Python 要带）
TARGETS = {
    "api-gateway":     {"app": "api-gateway",     "endpoint": "127.0.0.1:4317"},
    "order-service":   {"app": "order-service",   "endpoint": "http://127.0.0.1:4317"},
    "payment-service": {"app": "payment-service", "endpoint": "http://127.0.0.1:4317"},
}


def sh(cmd, stdin=None):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True, input=stdin)
    if r.returncode != 0:
        print(f"!! {cmd}\n{r.stdout}\n{r.stderr}")
        sys.exit(1)
    return r.stdout


def build_sidecar():
    return {
        "name": SIDECAR,
        "image": IMAGE,
        "imagePullPolicy": "IfNotPresent",
        "args": ["--config=/etc/otel-sidecar/config.yaml"],
        "resources": {
            "requests": {"cpu": "20m", "memory": "64Mi"},
            "limits": {"cpu": "300m", "memory": "256Mi"},
        },
        "securityContext": {
            "runAsNonRoot": True,
            "runAsUser": 10001,
            "allowPrivilegeEscalation": False,
            "capabilities": {"drop": ["ALL"]},
        },
        "volumeMounts": [
            {"name": "otel-sidecar-config", "mountPath": "/etc/otel-sidecar", "readOnly": True}
        ],
    }


def main():
    for deploy, cfg in TARGETS.items():
        raw = sh(f"kubectl -n {NS} get deploy {deploy} -o json")
        d = json.loads(raw)
        spec = d["spec"]["template"]["spec"]

        # 1) volume（幂等）
        vols = spec.setdefault("volumes", [])
        if not any(v.get("name") == "otel-sidecar-config" for v in vols):
            vols.append({"name": "otel-sidecar-config",
                         "configMap": {"name": "otel-sidecar-config", "optional": False}})

        # 2) sidecar 容器（先删同名再加，保证可重复执行）
        containers = [c for c in spec["containers"] if c["name"] != SIDECAR]
        containers.append(build_sidecar())
        spec["containers"] = containers

        # 3) 改应用容器的 OTLP 出口
        for c in containers:
            if c["name"] != cfg["app"]:
                continue
            env = c.setdefault("env", [])
            keys = {e["name"] for e in env}
            if "OTEL_EXPORTER_OTLP_ENDPOINT" in keys:
                for e in env:
                    if e["name"] == "OTEL_EXPORTER_OTLP_ENDPOINT":
                        e["value"] = cfg["endpoint"]
            else:
                env.append({"name": "OTEL_EXPORTER_OTLP_ENDPOINT", "value": cfg["endpoint"]})
            print(f"[{deploy}] {cfg['app']} endpoint -> {cfg['endpoint']}")

        # 去掉只读字段后 apply
        for k in ("resourceVersion", "uid", "creationTimestamp", "generation", "managedFields"):
            d["metadata"].pop(k, None)
        d.pop("status", None)
        sh("kubectl apply -f -", stdin=json.dumps(d))
        print(f"[{deploy}] sidecar 已注入")


if __name__ == "__main__":
    main()