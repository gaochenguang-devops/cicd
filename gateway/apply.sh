#!/usr/bin/env bash
# ============================================================================
# apply.sh —— 网关配置安全发布（在服务器上执行，由 440-deploy-gateway.ps1 调用）
#
# 与旧流程的区别：
#   旧：改 ConfigMap → kubectl apply → rollout restart（两个 Pod 全重启，配置错就是全站挂）
#   新：校验 → 备份 → 更新 ConfigMap → 等 kubelet 同步 → reloader 自动 reload
#       （Pod 不重启、连接不断）→ 19 域名回归 → 不通过自动回滚
#
# 用法：
#   bash apply.sh [--file /root/gateway/nginx.conf] [--no-verify] [--dry-run]
#
# 退出码：0 成功；1 校验/回归失败（已自动回滚）；2 参数或前置条件不满足
# ============================================================================
set -uo pipefail

NS=gateway
CM=gateway-nginx-conf
PREV=gateway-nginx-conf-prev
CONF=/root/gateway/nginx.conf
BASELINE=/root/gateway/expected-status.tsv
PREVFILE=/root/gateway/prev.nginx.conf     # 注意：不能叫 nginx.conf.prev —— 有人会拿它当 --file，
WORKDIR=/tmp/gw-apply                       # 结果在第 2 步被覆盖掉（踩过）
VIP=192.168.200.210
VERIFY=1
DRYRUN=0
SYNC_TIMEOUT=180   # kubelet 同步 ConfigMap 最长可达 2 分钟，别设太小

while [ $# -gt 0 ]; do
  case "$1" in
    --file) CONF="$2"; shift 2 ;;
    --no-verify) VERIFY=0; shift ;;
    --dry-run) DRYRUN=1; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "未知参数：$1"; exit 2 ;;
  esac
done

log(){ printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die(){ echo "✗ $*"; exit 2; }

mkdir -p "$WORKDIR"

########## 0. 前置检查（这些错误比配置写错更常见）##########
log "0/6 前置检查：$CONF"
[ -f "$CONF" ] || die "文件不存在"
if grep -q $'\r' "$CONF"; then
  die "文件含 CRLF（Windows 换行）。nginx 会把 \\r 当成配置的一部分，报奇怪的错。先转成 LF"
fi
# 全程用快照：后面第 2 步会写备份文件，若有人把 --file 指向备份文件就会被自己覆盖
SNAP=$WORKDIR/publish.conf
cp -f "$CONF" "$SNAP"
NEWMD5=$(md5sum "$SNAP" | cut -d' ' -f1)
SITES=$(grep -c 'server_name .*\.corp\.local' "$SNAP" || true)
[ "$SITES" -ge 1 ] || die "一个 corp.local 站点都没有，拒绝发布"

# 重复的 server_name 是复制粘贴最常见的错，nginx 不报错但只有一个生效
DUP=$(grep -o 'server_name [a-z0-9.-]*\.corp\.local' "$SNAP" | sort | uniq -d)
[ -z "$DUP" ] || die "server_name 重复：$DUP"

# 每个 server 段必须有一个 set $backend，否则 proxy_pass 会指向空值
NBACKEND=$(grep -c 'set \$backend ' "$SNAP" || true)
[ "$SITES" -eq "$NBACKEND" ] || log "  ⚠ server 段 $SITES 个、set \$backend $NBACKEND 处，数量不一致（继续，但请确认）"
log "  md5=${NEWMD5:0:8}  站点=$SITES"

########## 0.5 选 Pod ##########
# 只选 Running 且未被删除的 Pod。
# 注意：滚动更新期间旧 Pod 处于 Terminating，但 status.phase 仍是 Running，
# 光用 --field-selector=status.phase=Running 会把它带上，它挂的是旧配置，永远等不到新 md5。
running_pods(){
  kubectl -n $NS get pod -l app=gateway -o jsonpath='{.items[*].metadata.name}' 2>/dev/null \
    | tr ' ' '\n' | while read -r p; do
        [ -z "$p" ] && continue
        # kubectl 的 jsonpath 不支持 ! 取反，只能逐个查 deletionTimestamp 判"正在删除"
        dt=$(kubectl -n $NS get pod "$p" -o jsonpath='{.metadata.deletionTimestamp}' 2>/dev/null)
        st=$(kubectl -n $NS get pod "$p" -o jsonpath='{.status.phase}' 2>/dev/null)
        [ -z "$dt" ] && [ "$st" = "Running" ] && echo "$p"
      done
}
POD=$(running_pods | awk '{print $1}')
[ -n "$POD" ] || die "找不到 Running 的 gateway Pod"

########## 1. nginx -t（在真实 Pod 里验，证书/htpasswd 都是真路径）##########
log "1/6 语法与路径检查（nginx -t，在 Pod 内执行）"
kubectl -n $NS cp -c nginx "$SNAP" "$POD:/tmp/nginx-new.conf" >/dev/null 2>&1 || die "kubectl cp 失败"
if ! OUT=$(kubectl -n $NS exec "$POD" -c nginx -- nginx -t -c /tmp/nginx-new.conf 2>&1); then
  echo "$OUT" | sed 's/^/    /'
  kubectl -n $NS exec "$POD" -c nginx -- rm -f /tmp/nginx-new.conf >/dev/null 2>&1
  die "配置校验不通过，未做任何改动"
fi
echo "$OUT" | tail -1 | sed 's/^/    /'
kubectl -n $NS exec "$POD" -c nginx -- rm -f /tmp/nginx-new.conf >/dev/null 2>&1

if [ "$DRYRUN" = "1" ]; then
  log "dry-run：校验通过，未写入集群"
  exit 0
fi

########## 2. 备份当前生效配置（回滚的燃料）##########
log "2/6 备份当前生效配置"
kubectl -n $NS get cm $CM -o jsonpath='{.data.nginx\.conf}' > $WORKDIR/current.conf
CURMD5=$(md5sum $WORKDIR/current.conf | cut -d' ' -f1)
if [ "$CURMD5" = "$NEWMD5" ]; then
  log "  与集群一致（md5=${NEWMD5:0:8}），无需变更"
  exit 0
fi
cp -f $WORKDIR/current.conf "$PREVFILE"
if ! kubectl -n $NS create cm $PREV --from-file=nginx.conf="$PREVFILE" \
       --dry-run=client -o yaml | kubectl apply -f - >/dev/null 2>$WORKDIR/err; then
  cat $WORKDIR/err | sed 's/^/    /'
  die "备份上一版失败，未做任何改动（回滚兜底必须有，所以停在这里）"
fi
log "  旧 md5=${CURMD5:0:8}  已存为 ConfigMap $PREV 与 $PREVFILE"

########## 3. 应用 ##########
log "3/6 更新 ConfigMap"
if ! kubectl -n $NS create cm $CM --from-file=nginx.conf="$SNAP" \
       --dry-run=client -o yaml | kubectl apply -f - >/dev/null 2>$WORKDIR/err; then
  cat $WORKDIR/err | sed 's/^/    /'
  die "写入 ConfigMap 失败"
fi
log "  已提交（md5=${NEWMD5:0:8}）"

########## 4. 等 kubelet 同步 + reloader reload（不重启 Pod）##########
log "4/6 等待配置下发与热重载（最长 ${SYNC_TIMEOUT}s）"

# 把 ConfigMap 改回指定 md5 的内容，并等所有 Pod 落地（失败时用）
restore_to(){
  local target_file=$1 target_md5=$2 why=$3
  log "↩ 回滚（$why）：目标 md5=${target_md5:0:8}"
  kubectl -n $NS create cm $CM --from-file=nginx.conf="$target_file" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null 2>&1
  local dl=$(( $(date +%s) + SYNC_TIMEOUT ))
  for P in $(running_pods); do
    while :; do
      [ "$(kubectl -n $NS exec "$P" -c nginx -- md5sum /etc/gateway/nginx.conf 2>/dev/null | cut -d' ' -f1)" = "$target_md5" ] && break
      [ "$(date +%s)" -gt "$dl" ] && { log "  ⚠ $P 未在 ${SYNC_TIMEOUT}s 内回到旧配置，请人工检查"; break; }
      sleep 3
    done
  done
  sleep 8
  log "已回滚，验证：curl -sk -o /dev/null -w '%{http_code}\\n' --resolve gitlab.corp.local:443:$VIP https://gitlab.corp.local/"
}

DEADLINE=$(( $(date +%s) + SYNC_TIMEOUT ))
for P in $(running_pods); do
  while :; do
    INPOD=$(kubectl -n $NS exec "$P" -c nginx -- md5sum /etc/gateway/nginx.conf 2>/dev/null | cut -d' ' -f1)
    [ "$INPOD" = "$NEWMD5" ] && { log "  $P 文件已更新"; break; }
    if [ "$(date +%s)" -gt "$DEADLINE" ]; then
      restore_to $WORKDIR/current.conf "$CURMD5" "$P 在 ${SYNC_TIMEOUT}s 内未拿到新配置"
      die "$P 未同步新配置，已回滚到 ${CURMD5:0:8}（常见原因：kubelet 同步慢，重跑一次即可）"
    fi
    sleep 3
  done
done

sleep 8   # reloader 周期 5s，留一个周期
for P in $(running_pods); do
  if kubectl -n $NS logs "$P" -c reloader --tail=20 2>/dev/null | grep -q 'reloaded\|RELOAD FAILED\|CONFIG INVALID'; then
    kubectl -n $NS logs "$P" -c reloader --tail=2 2>/dev/null | sed "s/^/    $P: /"
  else
    log "  ⚠ $P reloader 没有输出 reload 记录，请人工确认"
  fi
done
RESTARTS=$(kubectl -n $NS get pod -l app=gateway -o jsonpath='{.items[*].status.containerStatuses[*].restartCount}' | tr ' ' '+' | bc 2>/dev/null || echo 0)
log "  当前累计重启次数：$RESTARTS（改配置不应该让它增加）"

########## 5. 回归测试 ##########
if [ "$VERIFY" = "1" ] && [ -f "$BASELINE" ]; then
  log "5/6 回归测试（基线：$BASELINE）"
  FAILED=""
  while IFS=$'\t' read -r HOST EXPECT NOTE || [ -n "$HOST" ]; do
    case "$HOST" in ''|'#'*) continue ;; esac
    [ "$EXPECT" = "skip" ] && { printf '    %-14s skip   %s\n' "$HOST" "$NOTE"; continue; }
    CODE=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 8 \
             --resolve "$HOST.corp.local:443:$VIP" "https://$HOST.corp.local/" 2>/dev/null)
    if echo ",$EXPECT," | grep -q ",$CODE,"; then
      printf '    %-14s %s  ✓\n' "$HOST" "$CODE"
    else
      printf '    %-14s %s  期望 %s  ✗\n' "$HOST" "$CODE" "$EXPECT"
      FAILED="$FAILED $HOST"
    fi
  done < "$BASELINE"

  if [ -n "$FAILED" ]; then
    echo
    log "✗ 回归失败：$FAILED"
    restore_to $WORKDIR/current.conf "$CURMD5" "回归不通过"
    exit 1
  fi
  log "  全部通过"
else
  log "5/6 跳过回归（--no-verify 或基线文件缺失）"
fi

########## 6. 完成 ##########
log "6/6 完成：md5=${NEWMD5:0:8}，站点 $SITES 个，Pod 未重启"
log "回滚：bash $0 --file $PREVFILE   （或 kubectl -n $NS get cm $PREV -o jsonpath='{.data.nginx\\.conf}' > $PREVFILE 后同上）"
rm -rf "$WORKDIR"