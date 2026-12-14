#!/usr/bin/env bash
# 单节点集群一键体检。只读，不改任何东西。
#
# 用法（在能跑 kubectl 的机器上）：
#   bash scripts/healthcheck/60-full-check.sh            # 全量
#   bash scripts/healthcheck/60-full-check.sh --brief    # 只看结论行
#
# 判定口径：
#   FAIL 会影响可用性（立即处理）；WARN 是隐患（排期处理）；OK 正常。
#   每条都打印实测值，不打印"应该是什么"——本仓库的规矩是不给没数字的结论。
set -uo pipefail
BRIEF=0
[ "${1:-}" = "--brief" ] && BRIEF=1

PASS=0; WARN=0; FAIL=0
# 注意：这三个函数必须显式 return 0。
# 本文件里有 `[ cond ] && ok "x" || warn "y"` 的写法，若 ok/bad 返回非 0
# （--brief 下 [ $BRIEF -eq 0 ] 求值为假就是非 0），会误走 || 分支，
# 把正常项打印成 WARN/FAIL。
ok()   { PASS=$((PASS+1)); [ $BRIEF -eq 0 ] && printf '  \033[32mOK\033[0m   %s\n' "$*"; return 0; }
warn() { WARN=$((WARN+1)); [ $BRIEF -eq 0 ] && printf '  \033[33mWARN\033[0m %s\n' "$*"; return 0; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n' "$*"; return 0; }
sec()  { [ $BRIEF -eq 0 ] && printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

# ---------- 1. 节点与工作负载 ----------
sec "1 节点 / 工作负载"
kubectl get nodes --no-headers | awk '{printf "  节点 %s %s %s\n",$1,$2,$5}'
NR=$(kubectl get nodes --no-headers | awk '$2!="Ready"' | wc -l)
[ "$NR" -eq 0 ] && ok "节点全部 Ready" || bad "$NR 个节点非 Ready"

BADPOD=$(kubectl get pods -A --no-headers | awk '$4!="Running" && $4!="Completed"' | wc -l)
[ "$BADPOD" -eq 0 ] && ok "无非 Running Pod（共 $(kubectl get pods -A --no-headers | wc -l) 个）" \
                    || bad "$BADPOD 个 Pod 状态异常：$(kubectl get pods -A --no-headers | awk '$4!="Running" && $4!="Completed"{printf "%s/%s(%s) ",$1,$2,$4}')"

PEND=$(kubectl get pvc -A --no-headers | awk '$3!="Bound"' | wc -l)
[ "$PEND" -eq 0 ] && ok "PVC 全部 Bound（$(kubectl get pvc -A --no-headers | wc -l) 个）" || bad "$PEND 个 PVC 未绑定"

HIGH=$(kubectl get pods -A --no-headers | awk '$5+0>=5' | wc -l)
[ "$HIGH" -eq 0 ] && ok "无 Pod 重启次数 >=5" \
                  || warn "$HIGH 个 Pod 重启 >=5：$(kubectl get pods -A --no-headers | awk '$5+0>=5{printf "%s/%s(%s) ",$1,$2,$5}')"

# ---------- 2. 容量 ----------
sec "2 容量（内存 / 磁盘 / inode）"
MEM_TOTAL=$(free -m | awk '/^Mem:/{print $2}')
MEM_AVAIL=$(free -m | awk '/^Mem:/{print $7}')
MEM_PCT=$(( (MEM_TOTAL-MEM_AVAIL)*100/MEM_TOTAL ))
if   [ "$MEM_AVAIL" -lt 2048 ]; then bad  "内存可用 ${MEM_AVAIL}Mi / ${MEM_TOTAL}Mi（${MEM_PCT}% 已用）——低于 2G 就有 OOM 风险"
elif [ "$MEM_AVAIL" -lt 4096 ]; then warn "内存可用 ${MEM_AVAIL}Mi / ${MEM_TOTAL}Mi（${MEM_PCT}% 已用）"
else ok "内存可用 ${MEM_AVAIL}Mi / ${MEM_TOTAL}Mi（${MEM_PCT}% 已用）"; fi

SWAP_USED=$(free -m | awk '/^Swap:/{print $3}')
[ "$SWAP_USED" -gt 256 ] && warn "swap 已用 ${SWAP_USED}Mi，说明发生过内存回收压力" || ok "swap 用量 ${SWAP_USED}Mi"

DISK_PCT=$(df / | awk 'NR==2{gsub("%","",$5);print $5}')
DISK_AVAIL=$(df -h / | awk 'NR==2{print $4}')
if   [ "$DISK_PCT" -ge 90 ]; then bad  "根盘 ${DISK_PCT}% 已用，剩 ${DISK_AVAIL}"
elif [ "$DISK_PCT" -ge 80 ]; then warn "根盘 ${DISK_PCT}% 已用，剩 ${DISK_AVAIL}"
else ok "根盘 ${DISK_PCT}% 已用，剩 ${DISK_AVAIL}"; fi

INODE_PCT=$(df -i / | awk 'NR==2{gsub("%","",$5);print $5}')
[ "$INODE_PCT" -ge 80 ] && warn "inode ${INODE_PCT}% 已用" || ok "inode ${INODE_PCT}% 已用"

OVR=$(kubectl describe node "$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')" 2>/dev/null \
      | awk '/^[[:space:]]+memory[[:space:]]/{print $5; exit}' | tr -d '(%)')
if [ -n "${OVR:-}" ] && [ "$OVR" -ge 150 ] 2>/dev/null; then
  warn "内存 limits 超卖 ${OVR}%（单节点无冗余，任一组件涨内存就可能 OOM）"
else
  ok "内存 limits 超卖 ${OVR:-?}%"
fi

# ---------- 3. 存储 ----------
sec "3 Longhorn 卷"
for v in $(kubectl -n longhorn-system get volumes.longhorn.io -o jsonpath='{.items[*].metadata.name}' 2>/dev/null); do
  R=$(kubectl -n longhorn-system get volumes.longhorn.io "$v" -o jsonpath='{.status.robustness}')
  N=$(kubectl -n longhorn-system get volumes.longhorn.io "$v" -o jsonpath='{.spec.numberOfReplicas}')
  [ "$R" = "healthy" ] && ok "$v robustness=$R replicas=$N" || warn "$v robustness=$R replicas=$N（单节点应设 1，否则永远 degraded）"
done

# ---------- 4. 监控 ----------
sec "4 监控 / 告警"
UP=$(curl -sk -u "${GATEWAY_BASIC_USER:-monitoring}:${GATEWAY_BASIC_PASS:-}" \
     'https://prometheus.corp.local/api/v1/query?query=count(up)' 2>/dev/null \
     | python3 -c "import sys,json;d=json.load(sys.stdin)['data']['result'];print(d[0]['value'][1] if d else '?')" 2>/dev/null)
DOWN=$(curl -sk -u "${GATEWAY_BASIC_USER:-monitoring}:${GATEWAY_BASIC_PASS:-}" \
     'https://prometheus.corp.local/api/v1/query?query=sum(up==0)' 2>/dev/null \
     | python3 -c "import sys,json;d=json.load(sys.stdin)['data']['result'];print(d[0]['value'][1] if d else '0')" 2>/dev/null)
[ "${DOWN:-0}" = "0" ] && ok "Prometheus target 全 up（${UP:-?} 个）" || bad "${DOWN} 个 target 掉线"

curl -sk -u "${GATEWAY_BASIC_USER:-monitoring}:${GATEWAY_BASIC_PASS:-}" \
  https://alertmanager.corp.local/api/v2/alerts 2>/dev/null | python3 -c "
import sys,json
try: a=json.load(sys.stdin)
except Exception: print('  WARN 无法读取 Alertmanager'); raise SystemExit
real=[x for x in a if x['labels'].get('alertname')!='Watchdog']
print('  当前 firing：%d 条%s' % (len(real), '' if not real else ' -> ' + ', '.join(sorted({x['labels']['alertname'] for x in real}))))
" 2>/dev/null

# ---------- 5. 凭据覆盖 ----------
sec "5 镜像拉取凭据覆盖"
# 只检查「Pod 镜像确实来自 harbor.corp.local」的 ns —— 拉公网镜像的 ns 不需要这个 secret
NEED=$(kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.spec.containers[*].image}{"\n"}{end}' 2>/dev/null \
       | grep -F 'harbor.corp.local' | awk '{print $1}' | sort -u)
MISSING=""
for ns in $NEED; do
  kubectl -n "$ns" get secret harbor-regcred >/dev/null 2>&1 || MISSING="$MISSING $ns"
done
if [ -z "$MISSING" ]; then
  ok "用 Harbor 镜像的 $(echo "$NEED" | grep -c . ) 个 ns 都有 harbor-regcred"
else
  warn "缺 harbor-regcred 的 ns:$MISSING（镜像本地有才不报错，重新调度/换节点会 ImagePullBackOff）"
fi

# ---------- 6. 备份 ----------
sec "6 备份新鲜度"
# 现行备份落在 /backup（sde 独立盘，由 scripts/backup/130-backup.sh 产出）；
# /home/backup 是历史路径，兼容保留。
BK=$(ls -1d /backup/2* /home/backup/2* 2>/dev/null | sort | tail -1)
if [ -n "$BK" ]; then
  AGE=$(( ( $(date +%s) - $(stat -c %Y "$BK") ) / 86400 ))
  [ "$AGE" -le 2 ] && ok "最近备份 $(basename "$BK")，${AGE} 天前" \
                   || warn "最近备份 $(basename "$BK")，${AGE} 天前（超过 2 天说明没有周期性任务）"
else warn "未找到 /backup/2* 全量备份"; fi
CRON_BK=$(crontab -l 2>/dev/null | grep -cE 'backup|dump' || true)
[ "${CRON_BK:-0}" -eq 0 ] && warn "crontab 里没有周期性备份任务（当前只有一次性手工备份）" || ok "crontab 有 ${CRON_BK} 条备份任务"

# ---------- 7. 证书 ----------
sec "7 入口证书"
END=$(echo | openssl s_client -connect 192.168.200.210:443 -servername gitlab.corp.local 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
if [ -n "$END" ]; then
  DAYS=$(( ( $(date -d "$END" +%s) - $(date +%s) ) / 86400 ))
  [ "$DAYS" -gt 30 ] && ok "gateway 证书到期 $END（剩 ${DAYS} 天）" || warn "gateway 证书仅剩 ${DAYS} 天"
else warn "无法读取 gateway 证书"; fi

# ---------- 8. 残留 ----------
sec "8 残留与垃圾"
EMPTY=$(for ns in $(kubectl get ns -o jsonpath='{.items[*].metadata.name}'); do
  p=$(kubectl -n "$ns" get pods --no-headers 2>/dev/null | wc -l)
  d=$(kubectl -n "$ns" get deploy,sts --no-headers 2>/dev/null | wc -l)
  [ "$p" -eq 0 ] && [ "$d" -eq 0 ] && echo "$ns"
done | grep -vE '^kube-|^cattle-|^fleet-|^cluster-fleet|^p-|^user-|^local$|^default$' | tr '\n' ' ')
[ -n "$EMPTY" ] && warn "空壳 ns（无 Pod 无工作负载）：$EMPTY" || ok "无业务空壳命名空间"

if command -v podman >/dev/null 2>&1; then
  PC=$(podman ps -a --format '{{.Names}}' 2>/dev/null | wc -l)
  [ "$PC" -gt 0 ] && warn "podman 仍有 ${PC} 个容器在跑（K8s 之外的单点）：$(podman ps -a --format '{{.Names}}' | tr '\n' ' ')" \
                  || ok "podman 无残留容器"
fi

printf '\n\033[1m结论：OK %d / WARN %d / FAIL %d\033[0m\n' "$PASS" "$WARN" "$FAIL"
[ "$FAIL" -gt 0 ] && exit 1
exit 0
