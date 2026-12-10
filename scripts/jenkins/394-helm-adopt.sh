#!/bin/bash
# 把已经存在的 Deployment / Service 交给 Helm 管理（adopt）
#
# 为什么需要这一步：
#   三个环境里的 maven-demo 都是早先用 kubectl 部署的，Helm 不知道它们的存在。
#   直接 helm install 会报 "rendered manifests contain a resource that already
#   exists. Unable to continue with install"，helm upgrade 也一样。
#
#   正规做法是 helm install --take-ownership，但那是 Helm 3.17 才有的参数，
#   本环境是 3.16.4，只能手工补三样标记：
#     label  app.kubernetes.io/managed-by=Helm
#     annot  meta.helm.sh/release-name=<release>
#     annot  meta.helm.sh/release-namespace=<ns>
#
#   补完之后 helm upgrade --install 会认为"这就是我的 release"，直接接管。
#
# 用法：python scripts/tools/ssh_exec.py --script scripts/jenkins/394-helm-adopt.sh
set -uo pipefail

RELEASE=maven-demo

echo "=== 给存量资源打 Helm 归属标记 ==="
for ns in dev-app test-app prod-app; do
  echo "--- $ns ---"
  for kind in deployment service; do
    if kubectl -n "$ns" get "$kind" "$RELEASE" >/dev/null 2>&1; then
      kubectl -n "$ns" label "$kind" "$RELEASE" \
        app.kubernetes.io/managed-by=Helm --overwrite >/dev/null
      kubectl -n "$ns" annotate "$kind" "$RELEASE" \
        meta.helm.sh/release-name="$RELEASE" \
        meta.helm.sh/release-namespace="$ns" --overwrite >/dev/null
      echo "  $kind/$RELEASE 已打标"
    else
      echo "  $kind/$RELEASE 不存在，跳过"
    fi
  done
done

echo
echo "=== 复核 ==="
for ns in dev-app test-app prod-app; do
  echo -n "  $ns deployment: "
  kubectl -n "$ns" get deploy "$RELEASE" \
    -o jsonpath='{.metadata.labels.app\.kubernetes\.io/managed-by} rev={.metadata.annotations.meta\.helm\.sh/release-name} ns={.metadata.annotations.meta\.helm\.sh/release-namespace}{"\n"}' 2>/dev/null || echo "(无)"
  echo -n "  $ns service:    "
  kubectl -n "$ns" get svc "$RELEASE" \
    -o jsonpath='{.metadata.labels.app\.kubernetes\.io/managed-by} rev={.metadata.annotations.meta\.helm\.sh/release-name}{"\n"}' 2>/dev/null || echo "(无)"
done

echo
echo "=== selector 一致性检查（Helm 升级时会校验，不一致会 field is immutable） ==="
for ns in dev-app test-app prod-app; do
  echo -n "  $ns: "
  kubectl -n "$ns" get deploy "$RELEASE" -o jsonpath='{.spec.selector.matchLabels}{"\n"}' 2>/dev/null || echo "(无)"
done
echo "  chart 侧固定为 {\"app\":\"maven-demo\"}（fullnameOverride + 只带一个 label）"