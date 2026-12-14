#!/usr/bin/env bash
# ============================================================================
# drift-check.sh —— 检查「仓库里的网关配置」与「集群里正在生效的配置」是否一致
#
# 为什么需要：5.7.1 那次 421 事故的根因不是配置写错，而是同一份配置存在 4 份
# 副本（集群 ConfigMap、/root/backup-gateway-nginx.conf、
# /root/gateway/20-nginx-config.yaml、/root/gw-manifests/20-nginx-config.yaml），
# 谁都不知道哪份算数。现在只允许一份源：gateway/nginx.conf，本脚本负责盯着。
#
# 用法：
#   bash drift-check.sh [配置文件]     # 默认 /root/gateway/nginx.conf
#   bash drift-check.sh --quiet        # 只在漂移时输出（给监控/CI 用）
#
# 退出码：0 一致；1 漂移（已打印差异）；2 前置条件不满足
# ============================================================================
set -uo pipefail
NS=gateway
CM=gateway-nginx-conf

QUIET=0
CONF=/root/gateway/nginx.conf
for a in "$@"; do
  case "$a" in
    --quiet|-q) QUIET=1 ;;
    -*) echo "未知参数：$a"; exit 2 ;;
    *) CONF="$a" ;;
  esac
done

[ -f "$CONF" ] || { echo "缺少配置文件 $CONF"; exit 2; }

REPO_MD5=$(md5sum "$CONF" | cut -d' ' -f1)
LIVE=$(mktemp)
trap 'rm -f "$LIVE"' EXIT
if ! kubectl -n $NS get cm $CM -o jsonpath='{.data.nginx\.conf}' > "$LIVE" 2>/dev/null; then
  echo "读不到 ConfigMap $NS/$CM"
  exit 2
fi
LIVE_MD5=$(md5sum "$LIVE" | cut -d' ' -f1)

if [ "$REPO_MD5" = "$LIVE_MD5" ]; then
  [ "$QUIET" = "1" ] || echo "OK 一致（md5=${REPO_MD5:0:8}）"
  exit 0
fi

echo "✗ 漂移！仓库 ${REPO_MD5:0:8} ≠ 集群 ${LIVE_MD5:0:8}"
echo "  站点数：仓库 $(grep -c 'server_name .*corp\.local' "$CONF") / 集群 $(grep -c 'server_name .*corp\.local' "$LIVE")"
echo "--- 差异（< 仓库   > 集群）---"
diff -u "$CONF" "$LIVE" | head -60
echo "--- 处理办法：确认哪边是想要的，然后 bash 440.sh --file <正确的那份> ---"
exit 1