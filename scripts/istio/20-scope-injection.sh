#!/usr/bin/env bash
# 收敛 istio 注入范围：只让业务命名空间进网格，基础设施/中间件全部退出
#
# 背景：2026-12-13 全集群 49 个 ns 都被打了 istio-injection=enabled。
# 但多数 Pod 是打标签之前建的，所以现在只有 14 个 Pod 带 sidecar —— 剩下 99 个 Pod
# 会在「下次重启」时才长出 sidecar，属于定时炸弹（内存、DNS、CronJob 挂死、NP 挡抓取）。
#
# 原则：网格是给业务微服务的；存储、CNI、DNS、证书、网关、数据库、CI 工具都不该进网格。
set -uo pipefail

# 保留注入的业务命名空间
KEEP="dev-app prod-app staging-app test-app otel-demo demo maven-gitops maven-gitops-dev maven-gitops-test hpa-demo podinfo"

echo "== 保留注入（业务）"
for ns in $KEEP; do
  if kubectl get ns "$ns" >/dev/null 2>&1; then
    kubectl label ns "$ns" istio-injection=enabled --overwrite >/dev/null
    echo "  keep   $ns"
  fi
done

echo "== 关闭注入（基础设施/中间件）"
for ns in $(kubectl get ns -o jsonpath='{.items[*].metadata.name}'); do
  case " $KEEP " in *" $ns "*) continue ;; esac
  if kubectl get ns "$ns" -o jsonpath='{.metadata.labels.istio-injection}' | grep -q enabled; then
    kubectl label ns "$ns" istio-injection- >/dev/null 2>&1
    echo "  off    $ns"
  fi
done

echo "== 结果"
kubectl get ns -o json | python3 -c '
import json,sys
on=[];off=0
for n in json.load(sys.stdin)["items"]:
    if n["metadata"].get("labels",{}).get("istio-injection")=="enabled":
        on.append(n["metadata"]["name"])
    else:
        off+=1
print("  注入开:", len(on), on)
print("  注入关:", off)'