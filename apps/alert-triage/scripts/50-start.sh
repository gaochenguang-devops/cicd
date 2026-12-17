#!/usr/bin/env bash
# 启动 / 停止告警研判服务（Linux）
# 用法：
#   ./scripts/50-start.sh              # 后台启动（写 logs/app.pid）
#   ./scripts/50-start.sh --foreground # 前台启动（systemd / docker 里用这个）
#   ./scripts/50-start.sh stop         # 停止
#   ./scripts/50-start.sh restart      # 重启
#   ./scripts/50-start.sh status       # 看状态 + healthz
set -euo pipefail

log() { printf '%s\n' "$*"; }
err() { printf '%s\n' "$*" >&2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PORT="${TRIAGE_PORT:-8095}"
PIDFILE="$ROOT/logs/app.pid"
LOGDIR="$ROOT/logs"
if [[ ! -d "$ROOT/app" ]]; then
  err "找不到 $ROOT/app：本脚本必须放在仓库的 scripts/ 目录下（当前解析出的 ROOT=$ROOT）"
  exit 2
fi
cd "$ROOT"
mkdir -p "$LOGDIR"

# 优先用虚拟环境里的解释器；没有就退到系统 python3
if [[ -z "${PYTHON:-}" ]]; then
  if [[ -x "$ROOT/.venv/bin/python" ]]; then PYTHON="$ROOT/.venv/bin/python"
  else PYTHON="$(command -v python3)"; fi
fi

# 健康检查：成功打印 JSON，失败返回非 0
health() {
  "$PYTHON" -c 'import json,sys,urllib.request
port=sys.argv[1]
try:
    with urllib.request.urlopen("http://127.0.0.1:%s/healthz"%port, timeout=3) as r:
        print(json.dumps(json.load(r), ensure_ascii=False))
except Exception:
    sys.exit(1)' "$1"
}

pid_of_port() {
  # 先看 ss，再退 ss -lntp 无权限时的 lsof
  local p=""
  p="$(ss -lntp 2>/dev/null | awk -v port=":${PORT}" '$4 ~ port {print $NF}' | grep -o 'pid=[0-9]*' | head -1 | cut -d= -f2 || true)"
  if [[ -z "$p" ]]; then
    p="$(ss -lnt 2>/dev/null | awk -v port=":${PORT}" '$4 ~ port {print "?"; exit}' || true)"
  fi
  printf '%s' "$p"
}

stop_svc() {
  local stopped=0
  if [[ -f "$PIDFILE" ]]; then
    local pid; pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      log "  停止 PID=$pid（来自 $PIDFILE）"
      kill "$pid" 2>/dev/null || true
      for _ in $(seq 1 10); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
      kill -0 "$pid" 2>/dev/null && kill -9 "$pid" 2>/dev/null || true
      stopped=1
    fi
    rm -f "$PIDFILE"
  fi
  local p; p="$(pid_of_port)"
  if [[ -n "$p" && "$p" != "?" ]]; then
    log "  端口 $PORT 仍被占用，停止 PID=$p"
    kill "$p" 2>/dev/null || true
    sleep 2
    kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null || true
    stopped=1
  fi
  [[ $stopped -eq 1 ]] || log "  没有在跑的服务"
}

start_fg() {
  log "[1/3] 依赖自检"
  "$PYTHON" -c "import fastapi, uvicorn, pydantic_settings, httpx, redis, yaml; print('  deps ok')" \
    || { err "  缺少依赖，请先执行：$PYTHON -m pip install -r requirements.txt"; exit 1; }
  log "[2/3] 启动 uvicorn（前台，0.0.0.0:$PORT）"
  exec "$PYTHON" -m uvicorn app.main:app --host 0.0.0.0 --port "$PORT" --proxy-headers
}

start_bg() {
  log "[1/4] 检查端口 $PORT"
  stop_svc

  log "[2/4] 依赖自检"
  "$PYTHON" -c "import fastapi, uvicorn, pydantic_settings, httpx, redis, yaml; print('  deps ok')" \
    || { err "  缺少依赖，请先执行：$PYTHON -m pip install -r requirements.txt"; exit 1; }

  log "[3/4] 启动 uvicorn（后台，日志 $LOGDIR/stdout.log）"
  local launcher=()
  command -v setsid >/dev/null 2>&1 && launcher=(setsid)   # 有 setsid 就脱离终端，没有就普通 nohup
  nohup "${launcher[@]}" "$PYTHON" -m uvicorn app.main:app --host 0.0.0.0 --port "$PORT" --proxy-headers \
    >>"$LOGDIR/stdout.log" 2>>"$LOGDIR/stderr.log" &
  echo $! >"$PIDFILE"
  log "  PID=$(cat "$PIDFILE")"

  log "[4/4] 等待就绪"
  for _ in $(seq 1 30); do
    sleep 1
    if out="$(health "$PORT" 2>/dev/null)"; then
      log "  健康检查通过：$out"
      log "  接口文档：http://127.0.0.1:$PORT/docs"
      return 0
    fi
  done
  err "  启动超时，看 $LOGDIR/stderr.log："
  tail -n 20 "$LOGDIR/stderr.log" >&2 || true
  return 1
}

status_svc() {
  local pid=""
  [[ -f "$PIDFILE" ]] && pid="$(cat "$PIDFILE" 2>/dev/null || true)"
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    log "运行中：PID=$pid 端口=$PORT"
  else
    log "未运行（PID 文件：${PIDFILE}）"
  fi
  health "$PORT" || log "healthz 不通"
}

case "${1:-start}" in
  start)      start_bg ;;
  --foreground|foreground|fg) start_fg ;;
  stop)       stop_svc ;;
  restart)    stop_svc; start_bg ;;
  status)     status_svc ;;
  *) err "未知参数：$1（可用：start | stop | restart | status | --foreground）"; exit 2 ;;
esac
