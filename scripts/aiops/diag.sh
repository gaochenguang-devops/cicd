#!/bin/sh
# 日志研判小工具：收集现场日志 → 调 AIOps 网关（Ollama）→ 打印 JSON 结论
# 用法（在服务器上执行）：
#   diag.sh --kubectl <命名空间>/<Pod> [行数] [问题]
#   diag.sh --journal <systemd 单元> [问题]
#   diag.sh --file <日志文件> [问题]
#   diag.sh --text '<粘贴的内容>' [问题]
#   diag.sh --stdin [问题]            # 从标准输入读日志
#   diag.sh --alerts [条数]           # 查看最近告警研判结果
set -e

GW="http://127.0.0.1:8095"
TOKEN=$(sed -n 's/^AIOPS_TOKEN=//p' /data/aiops/aiops.env 2>/dev/null | head -1)
LOG="/tmp/aiops-log.$$"
REQ="/tmp/aiops-req.$$"
trap 'rm -f "$LOG" "$REQ"' EXIT

usage() {
  sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
  exit 1
}

MODE="$1"; [ -z "$MODE" ] && usage
shift || true
question="请研判这段日志的根因、影响与下一步检查"

case "$MODE" in
  --kubectl)
    spec="$1"; shift || true
    ns=${spec%%/*}; pod=${spec##*/}
    [ "$ns" = "$pod" ] && { echo "参数要写成 <命名空间>/<Pod名>"; exit 1; }
    lines=150
    case "${1:-}" in [0-9]*) lines="$1"; shift;; esac
    [ -n "${1:-}" ] && question="$1"
    kubectl -n "$ns" logs "$pod" --tail="$lines" --all-containers > "$LOG" 2>&1 || true
    ;;
  --journal)
    unit="$1"; shift || true
    [ -n "${1:-}" ] && question="$1"
    journalctl -u "$unit" -n 200 --no-pager > "$LOG" 2>&1 || true
    ;;
  --file)
    f="$1"; shift || true
    [ -n "${1:-}" ] && question="$1"
    tail -n 200 "$f" > "$LOG" 2>&1 || true
    ;;
  --text)
    printf '%s\n' "$1" > "$LOG"
    shift || true
    [ -n "${1:-}" ] && question="$1"
    ;;
  --stdin)
    [ -n "${1:-}" ] && question="$1"
    cat > "$LOG"
    ;;
  --alerts)
    n="${1:-5}"
    curl -sS "$GW/alerts?token=$TOKEN&limit=$n" | python3 -m json.tool
    exit 0
    ;;
  *) usage ;;
esac

if [ ! -s "$LOG" ]; then
  echo "没采集到日志（检查命名空间/Pod 名或单元名）" >&2
  exit 1
fi

python3 - "$question" "$LOG" > "$REQ" <<'PY'
import json, sys
text = open(sys.argv[2], encoding='utf-8', errors='replace').read()
print(json.dumps({"text": text[:6000], "question": sys.argv[1]}, ensure_ascii=False))
PY

bytes=$(wc -c < "$LOG")
echo "--- 已采集 ${bytes} 字节日志，等待模型研判（8B，通常 10~60 秒）---" >&2
curl -sS --max-time 300 -X POST -H 'Content-Type: application/json' \
  --data-binary @"$REQ" "$GW/diagnose?token=$TOKEN" | python3 -m json.tool
