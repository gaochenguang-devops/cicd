#!/usr/bin/env bash
# ============================================================================
# 446-nodeport-to-clusterip.sh —— 把所有 NodePort 类型的 Service 收敛成 ClusterIP
#
# 为什么：NodePort 在每台节点上开高位端口（30000-32767），绕过了网关的 TLS、
# Basic Auth 和访问日志，等于在办公网给每个系统开了个"后门"。收敛之后对外只有
# 一个入口 192.168.200.210:443（gateway），排障时才临时 port-forward。
#
# 幂等：已经是 ClusterIP 的跳过。
# 用法：
#   bash 446-nodeport-to-clusterip.sh --check     # 只列，不改
#   bash 446-nodeport-to-clusterip.sh             # 执行
#   bash 446-nodeport-to-clusterip.sh --rollback  # 按备份清单恢复 NodePort（nodePort 会重新分配）
# ============================================================================
set -uo pipefail
MODE=${1:-apply}
BAK=/root/gateway/svc-nodeport-backup.tsv

list_np(){
  kubectl get svc -A -o jsonpath='{range .items[?(@.spec.type=="NodePort")]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.spec.ports[*].nodePort}{"\n"}{end}'
}

if [ "$MODE" = "--check" ]; then
  echo "=== 当前 NodePort 服务 ==="
  kubectl get svc -A --no-headers -o custom-columns="NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type,PORTS:.spec.ports[*].port,NP:.spec.ports[*].nodePort" | awk '$3=="NodePort"'
  exit 0
fi

if [ "$MODE" = "--rollback" ]; then
  [ -f "$BAK" ] || { echo "没找到备份清单 $BAK"; exit 2; }
  while read -r ns name type; do
    [ -z "${ns:-}" ] && continue
    echo "恢复 $ns/$name -> NodePort"
    kubectl -n "$ns" patch svc "$name" --type merge -p '{"spec":{"type":"NodePort"}}' >/dev/null
  done < "$BAK"
  kubectl get svc -A --no-headers -o custom-columns="NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type" | awk '$3=="NodePort"'
  exit 0
fi

# 记一份清单，出问题能照着恢复（nodePort 号恢复不了，K8s 会重新分配，但类型能回去）
# 注意：已有清单不覆盖 —— 重复执行时若把清单清空，就再也回不去了（原版就踩过这个坑）
if [ -s "$BAK" ]; then
  echo "沿用已有备份清单（不覆盖）：$BAK"
else
  : > "$BAK"
  list_np | while read -r ns name ports; do
    [ -z "$ns" ] && continue
    printf '%s\t%s\tNodePort\t%s\n' "$ns" "$name" "$ports" >> "$BAK"
  done
  echo "生成备份清单：$BAK"
fi
cat "$BAK"
echo

FAIL=0
while IFS=$'\t' read -r ns name _ ports; do
  [ -z "$ns" ] && continue
  printf '%-22s %-26s %-28s -> ' "$ns" "$name" "$ports"
  if kubectl -n "$ns" patch svc "$name" --type merge -p '{"spec":{"type":"ClusterIP"}}' >/dev/null 2>&1; then
    echo "ClusterIP"
  else
    echo "失败"; FAIL=$((FAIL+1))
  fi
done < "$BAK"

echo
echo "=== 结果 ==="
kubectl get svc -A --no-headers -o custom-columns="NS:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.type,NP:.spec.ports[*].nodePort" | awk '$3=="NodePort"{print "  ✗ 仍是 NodePort:", $1"/"$2; n++} END{if(!n) print "  ✓ 已无 NodePort 类型服务"}'
exit $FAIL