#!/bin/bash
# 验证 Helm 部署结果：release 状态、镜像 tag、Pod、服务自测、可用回滚版本
#
# 用法：
#   python scripts/tools/ssh_exec.py --script scripts/jenkins/398-verify-helm-deploy.sh
#
# 只看某一个环境时，把下面的 ENVS 改成 "dev" 这种单值。
set -uo pipefail

RELEASE=maven-demo
ENVS="dev test prod"

echo "=== Helm release ==="
printf "  %-8s %-8s %-9s %-10s %s\n" 环境 命名空间 REVISION 状态 更新时间
for e in $ENVS; do
  ns="${e}-app"
  line=$(helm -n "$ns" list 2>/dev/null | awk -v r="$RELEASE" '$1==r {print $3" "$4" "$6" "$7}')
  printf "  %-8s %-8s %s\n" "$e" "$ns" "${line:-（未接管）}"
done

echo
echo "=== 部署实际状态 ==="
for e in $ENVS; do
  ns="${e}-app"
  echo "--- $ns ---"
  kubectl -n "$ns" get deploy "$RELEASE" \
    -o jsonpath='  image={.spec.template.spec.containers[0].image}{"\n"}  replicas={.spec.replicas} ready={.status.readyReplicas} updated={.status.updatedReplicas}{"\n"}  managed-by={.metadata.labels.app\.kubernetes\.io/managed-by}{"\n"}' 2>/dev/null \
    || { echo "  （无 Deployment）"; continue; }
  kubectl -n "$ns" get pods -l app="$RELEASE" \
    -o custom-columns='  NAME:.metadata.name,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount,AGE:.status.startTime' 2>/dev/null
done

echo
echo "=== 服务自测（集群内 wget / 与 /healthz） ==="
# 注意：三个命名空间有 ResourceQuota（env-quota），临时 Pod 不声明 resources 会被直接拒绝，
# 报 "failed quota: env-quota: must specify limits.cpu..."，所以 overrides 里必须带 resources。
for e in $ENVS; do
  ns="${e}-app"
  out=$(kubectl -n "$ns" run "smoke-$RANDOM" --rm -i --restart=Never \
    --image=192.168.200.12:30090/library/eclipse-temurin:21-jre-alpine-patched \
    --overrides='{"spec":{"containers":[{"name":"c","image":"192.168.200.12:30090/library/eclipse-temurin:21-jre-alpine-patched","command":["sh","-c","wget -q -O - -T 3 http://maven-demo.'"$ns"'.svc.cluster.local:8080/ || echo FAIL"],"resources":{"requests":{"cpu":"10m","memory":"32Mi"},"limits":{"cpu":"100m","memory":"128Mi"}}}]}}' \
    --timeout=60s 2>&1 | tr -d '\r' | tr '\n' ' ')
  echo "  $ns: ${out:-（无输出）}"
done

echo
echo "=== 可回滚的历史版本 ==="
for e in $ENVS; do
  ns="${e}-app"
  echo "--- $ns ---"
  helm -n "$ns" history "$RELEASE" 2>/dev/null | tail -4 | sed 's/^/  /' || echo "  （未接管）"
done

echo
echo "=== 回滚命令备查 ==="
echo "  helm -n dev-app  rollback $RELEASE          # 回上一版"
echo "  helm -n dev-app  rollback $RELEASE 1        # 回到指定 revision"
echo "  helm -n dev-app  status   $RELEASE"