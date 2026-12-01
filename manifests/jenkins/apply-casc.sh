#!/usr/bin/env bash
# ==============================================================================
# apply-casc.sh —— Jenkins JCasC 配置热更新（不重启 Pod，不打断构建）
#
# 背景：Jenkins 用 Configuration as Code 管理安全域/凭据/云/插件配置。
#      JCasC 默认在启动时读取配置，于是"改配置"看起来必须重启。
#      实际上 configuration-as-code 插件提供 reload 接口，改完可直接热加载：
#      构建不中断、agent 不掉线、登录态不失效。
#
# 用法（在能访问 Jenkins 的机器上执行，例如集群节点）：
#   JENKINS_PASS=xxxx ./apply-casc.sh manifests/jenkins/casc
#   或显式指定：
#   JENKINS_URL=http://192.168.200.12:30088 JENKINS_USER=breakglass \
#   JENKINS_PASS=xxxx NAMESPACE=jenkins ./apply-casc.sh ./casc
#
# 参数：$1 = JCasC 配置目录（含 00-credentials.yaml / 10-core.yaml / ...）
#
# 退出码：
#   0  配置已更新并热重载成功
#   1  参数/连接问题
#   2  ConfigMap 更新失败（集群侧未改动成功）
#   3  Pod 内挂载未刷新或热重载失败（ConfigMap 已更新，可稍后重跑）
# ==============================================================================
set -uo pipefail

CASC_DIR="${1:-${CASC_DIR:-}}"
NAMESPACE="${NAMESPACE:-jenkins}"
CONFIGMAP="${CONFIGMAP:-jenkins-casc}"
DEPLOY="${DEPLOY:-jenkins}"
JENKINS_URL="${JENKINS_URL:-http://192.168.200.12:30088}"
JENKINS_USER="${JENKINS_USER:-breakglass}"
JENKINS_PASS="${JENKINS_PASS:-}"
MOUNT_DIR="/var/jenkins_home/casc"

die() { echo "[apply-casc] ERROR: $*" >&2; exit "${2:-1}"; }
log() { echo "[apply-casc] $*"; }

[ -n "$CASC_DIR" ] || die "用法: $0 <casc 目录>"
[ -d "$CASC_DIR" ] || die "目录不存在: $CASC_DIR"
[ -n "$JENKINS_PASS" ] || die "缺少 JENKINS_PASS"

shopt -s nullglob
FILES=("$CASC_DIR"/*.yaml)
[ "${#FILES[@]}" -gt 0 ] || die "目录里没有 .yaml 文件: $CASC_DIR"

# ---------- 0. 提交前体检：YAML 语法 + 顶层键不重复 + 必备键存在 ----------
python3 - "${FILES[@]}" <<'PY' || die "配置体检失败，已中止（集群未改动）"
import sys, yaml
seen = {}
ok = True
for p in sys.argv[1:]:
    try:
        with open(p, encoding='utf-8') as f:
            doc = yaml.safe_load(f)
    except Exception as e:
        print(f"[FAIL] {p}: YAML 语法错误 -> {e}"); ok = False; continue
    if not isinstance(doc, dict):
        print(f"[FAIL] {p}: 顶层必须是映射"); ok = False; continue
    for k in doc:
        if k in seen:
            print(f"[FAIL] 顶层键 {k} 在 {seen[k]} 与 {p} 中重复（JCasC 目录模式不允许）"); ok = False
        seen[k] = p
    print(f"[ OK ] {p}: {sorted(doc.keys())}")
for need in ('credentials', 'jenkins'):
    if need not in seen:
        print(f"[FAIL] 缺少顶层键 {need}（缺了会导致凭据被清空或安全域丢失）"); ok = False
sys.exit(0 if ok else 1)
PY

# ---------- 1. 备份当前 ConfigMap ----------
TS="$(date +%Y%m%d-%H%M%S)"
BAK="/tmp/${CONFIGMAP}-backup-${TS}.tar.gz"
kubectl -n "$NAMESPACE" get configmap "$CONFIGMAP" -o yaml > "/tmp/${CONFIGMAP}-backup-${TS}.yaml" 2>/dev/null \
  && log "已备份 ConfigMap -> /tmp/${CONFIGMAP}-backup-${TS}.yaml" \
  || log "当前 ConfigMap 不存在，跳过备份"

# ---------- 2. 更新 ConfigMap（只改数据，不动 Deployment） ----------
kubectl -n "$NAMESPACE" create configmap "$CONFIGMAP" \
  --from-file="$CASC_DIR" \
  --dry-run=client -o yaml | kubectl apply -f - || { log "ConfigMap 更新失败"; exit 2; }

# ---------- 3. 等 Pod 内挂载刷新（kubelet 同步有延迟，直接 reload 会读到旧文件） ----------
log "等待 Pod 内配置刷新（$MOUNT_DIR）..."
refresh_ok=0
for i in $(seq 1 40); do
  same=1
  for f in "${FILES[@]}"; do
    base="$(basename "$f")"
    local_sha="$(sha256sum "$f" | awk '{print $1}')"
    remote_sha="$(kubectl -n "$NAMESPACE" exec "deploy/$DEPLOY" -- sha256sum "$MOUNT_DIR/$base" 2>/dev/null | awk '{print $1}')"
    [ "$local_sha" = "$remote_sha" ] || { same=0; break; }
  done
  if [ "$same" = 1 ]; then refresh_ok=1; log "Pod 内配置已刷新（等待 $((i*3))s）"; break; fi
  sleep 3
done
[ "$refresh_ok" = 1 ] || { log "Pod 内配置 120s 未刷新，已中止（ConfigMap 已更新，可稍后重跑）"; exit 3; }

# ---------- 4. 触发热重载（关键：不重启） ----------
JAR="$(mktemp)"; trap 'rm -f "$JAR"' EXIT
BASE="${JENKINS_URL%/}"

login_html="$(curl -sS -c "$JAR" "$BASE/login")" || die "无法连接 $BASE"
crumb="$(printf '%s' "$login_html" | sed -n 's/.*name="Jenkins-Crumb"[^>]*value="\([^"]*\)".*/\1/p' | head -1)"
curl -sS -b "$JAR" -c "$JAR" -o /dev/null \
  --data-urlencode "j_username=$JENKINS_USER" \
  --data-urlencode "j_password=$JENKINS_PASS" \
  --data "from=/" --data "Jenkins-Crumb=$crumb" \
  "$BASE/securityRealm/escapeHatch"

api="$(curl -sS -b "$JAR" "$BASE/crumbIssuer/api/json")"
cf="$(printf '%s' "$api" | sed -n 's/.*"crumbRequestField":"\([^"]*\)".*/\1/p')"
cv="$(printf '%s' "$api" | sed -n 's/.*"crumb":"\([^"]*\)".*/\1/p')"
[ -n "$cf" ] && [ -n "$cv" ] || die "登录失败或拿不到 crumb"

code="$(curl -sS -o /dev/null -w '%{http_code}' -b "$JAR" -H "$cf: $cv" -X POST "$BASE/configuration-as-code/reload")"
case "$code" in
  200|302) log "热重载成功（HTTP $code），Jenkins 未重启" ;;
  *)
    log "热重载失败（HTTP $code）：ConfigMap 已更新但未生效。"
    log "可在 web 端 Manage Jenkins -> Configuration as Code -> Reload 重试；"
    log "或回滚：kubectl -n $NAMESPACE apply -f /tmp/${CONFIGMAP}-backup-${TS}.yaml 后再 reload"
    exit 3
    ;;
esac

# ---------- 5. 冒烟：Jenkins 仍在服务、Pod 未重启 ----------
sleep 3
health="$(curl -sS -o /dev/null -w '%{http_code}' "$BASE/login")"
log "Jenkins /login HTTP=$health（应为 200）"
kubectl -n "$NAMESPACE" get pods -l "app=$DEPLOY" \
  -o custom-columns='POD:.metadata.name,RESTARTS:.status.containerStatuses[0].restartCount,START:.status.startTime'
