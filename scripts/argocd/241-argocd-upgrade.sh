#!/usr/bin/env bash
# =============================================================================
# ArgoCD 版本升级脚本（install.yaml 直装方式）
#
# 背景：本项目 ArgoCD 是 install.yaml 直装（无 helm release），升级不能靠
#       helm upgrade，只能重新 apply 目标版本的官方 install.yaml。
#
# 【核心坑】官方 install.yaml 里带着 argocd-cm / argocd-rbac-cm /
#   argocd-cmd-params-cm 的**空默认值**。直接 apply 会把你在这些 CM 里的
#   自定义内容整个冲掉——本脚本作者实测踩过：rbac-cm 的 policy.csv 从
#   786 字节变 0，所有 SSO 组（corp-devs/corp-sre/corp-release-manager）
#   瞬间掉权限，只剩 admin 能用。
#   本脚本的做法是：apply 前把三个 CM 从清单里「摘掉」，apply 后再把
#   备份里的 data 段 patch 回去。这样升级只换镜像和 CRD，不动你的配置。
#
# 用法：
#   ./241-argocd-upgrade.sh check              # 只看当前版本、目标版本、有无新版本
#   ./241-argocd-upgrade.sh plan  v3.6.3       # 下载 + 预演，不改集群
#   ./241-argocd-upgrade.sh apply v3.6.3       # 正式升级（自动备份 + 保护 CM）
#   ./241-argocd-upgrade.sh rollback           # 用最近一次备份回滚到旧版本
#   ./241-argocd-upgrade.sh verify             # 升级后体检
#
# 前置：kubectl 已连到目标集群；能访问 github.com 和 quay.io。
# =============================================================================
set -euo pipefail

NS="${ARGO_NS:-argocd}"
BACKUP_ROOT="${BACKUP_ROOT:-/root}"
TARGET="${2:-}"
KEEP_BACKUPS="${KEEP_BACKUPS:-5}"

C_G=$'\033[32m'; C_Y=$'\033[33m'; C_R=$'\033[31m'; C_B=$'\033[36m'; C_0=$'\033[0m'
ok()   { echo "${C_G}  OK  ${C_0} $*"; }
warn() { echo "${C_Y}  !!  ${C_0} $*"; }
die()  { echo "${C_R} FAIL ${C_0} $*" >&2; exit 1; }
sec()  { echo; echo "${C_B}== $* ==${C_0}"; }

need() { command -v "$1" >/dev/null 2>&1 || die "缺少命令: $1"; }
need kubectl; need curl; need python3

current_version() {
  # ArgoCD 没有 /api/v1/version，版本要从镜像 tag 或 /api/version 读
  kubectl -n "$NS" get deploy argocd-server \
    -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null \
    | sed 's/.*://'
}

latest_version() {
  # 优先 GitHub API；服务器常因网络策略拿不到 api.github.com，
  # 退一步用 releases/latest 的 302 重定向地址反推 tag。
  local v t
  v=$(curl -s --max-time 15 https://api.github.com/repos/argoproj/argo-cd/releases/latest \
      2>/dev/null | python3 -c 'import sys,json;print(json.load(sys.stdin).get("tag_name",""))' 2>/dev/null || true)
  if [ -n "$v" ]; then echo "$v"; return; fi
  t=$(curl -sIL --max-time 12 https://github.com/argoproj/argo-cd/releases/latest \
      -o /dev/null -w '%{url_effective}' 2>/dev/null | sed 's#.*/tag/##' || true)
  if [ -n "$t" ] && [ "$t" != "https://github.com/argoproj/argo-cd/releases/latest" ]; then
    echo "$t （取自重定向）"; return
  fi
  echo "(查询失败：该主机访问不了 GitHub，手动查 https://github.com/argoproj/argo-cd/releases )"
}

do_check() {
  sec "当前版本"
  local cur; cur=$(current_version)
  echo "  namespace : $NS"
  echo "  当前版本  : ${cur:-未安装}"
  echo "  最新版本  : $(latest_version)"
  echo
  echo "  组件镜像："
  kubectl -n "$NS" get pods -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.containers[0].image}{"\n"}{end}' \
    | sed 's/^/    /'
  echo
  echo "  自定义配置现状（升级保护的目标）："
  printf "    rbac policy.csv      %s 字节\n" "$(kubectl -n "$NS" get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}' 2>/dev/null | wc -c)"
  printf "    rbac policy.default  %s\n" "$(kubectl -n "$NS" get cm argocd-rbac-cm -o jsonpath='{.data.policy\.default}' 2>/dev/null)"
  printf "    cm url               %s\n" "$(kubectl -n "$NS" get cm argocd-cm -o jsonpath='{.data.url}' 2>/dev/null)"
}

do_backup() {
  local ts dir
  ts=$(date +%Y%m%d-%H%M%S)
  dir="${BACKUP_ROOT}/argocd-backup-${ts}"
  mkdir -p "$dir"
  sec "备份到 $dir"
  kubectl -n "$NS" get cm argocd-cm            -o yaml > "$dir/cm-argocd-cm.yaml"
  kubectl -n "$NS" get cm argocd-rbac-cm       -o yaml > "$dir/cm-argocd-rbac-cm.yaml"
  kubectl -n "$NS" get cm argocd-cmd-params-cm -o yaml > "$dir/cm-argocd-cmd-params-cm.yaml"
  kubectl -n "$NS" get cm argocd-zh-proxy      -o yaml > "$dir/cm-argocd-zh-proxy.yaml" 2>/dev/null || true
  kubectl -n "$NS" get applications,applicationsets,appprojects -o yaml > "$dir/resources.yaml"
  kubectl -n "$NS" get deploy,sts,svc,sa  -o yaml > "$dir/workloads.yaml"
  kubectl -n "$NS" get secret -l argocd.argoproj.io/secret-type=repository -o yaml > "$dir/repo-secrets.yaml"
  # CRD 全量有 2MB+ 且随版本变，备份完整 YAML 意义不大（回滚时直接 apply 旧版 install.yaml 即可）。
  # 这里只记录清单和关键字段，用于事后比对「升级前后 CRD 有没有少、schema 版本有没有变」。
  {
    echo "# 升级前 CRD 快照（仅清单，恢复请用旧版 install.yaml）"
    kubectl get crd -o custom-columns=\
'NAME:.metadata.name,VERSIONS:.spec.versions[*].name,GROUP:.spec.group' 2>/dev/null \
      | grep -E "NAME|argoproj.io"
  } > "$dir/crds.txt"
  du -sh "$dir" | sed 's/^/    /'
  ok "备份完成"
  echo "$dir"
}

# 从官方 install.yaml 里删掉三个 CM 的定义，防止它们覆盖自定义配置
strip_configmaps() {
  local src="$1" dst="$2"
  python3 - "$src" "$dst" <<'PY'
import sys, re
src, dst = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8").read()
docs = re.split(r'(?m)^---\s*$', text)
keep, dropped = [], []
for d in docs:
    m = re.search(r'(?m)^kind:\s*ConfigMap\s*$', d)
    name = re.search(r'(?m)^  name:\s*(\S+)\s*$', d)
    if m and name and name.group(1).startswith("argocd-") and name.group(1) in (
        "argocd-cm", "argocd-rbac-cm", "argocd-cmd-params-cm"):
        dropped.append(name.group(1))
        continue
    keep.append(d)
open(dst, "w", encoding="utf-8").write("\n---\n".join(keep))
print("  已从清单中剥离的 ConfigMap:", ", ".join(sorted(set(dropped))) or "(无)")
PY
}

do_download() {
  local ver="$1" out="/tmp/argocd-install-${ver}.yaml"
  sec "下载 ${ver} 的 install.yaml"
  curl -fsSL --max-time 120 \
    "https://raw.githubusercontent.com/argoproj/argo-cd/${ver}/manifests/install.yaml" \
    -o "$out" || die "下载失败，检查网络或版本号（要带 v 前缀，如 v3.6.3）"
  echo "  大小: $(stat -c%s "$out") 字节"
  grep -q "quay.io/argoproj/argocd:${ver}" "$out" \
    && ok "镜像 tag 校验通过: quay.io/argoproj/argocd:${ver}" \
    || warn "清单里没找到 ${ver} 的镜像 tag，请确认版本号"
  local stripped="/tmp/argocd-install-${ver}-noconfig.yaml"
  strip_configmaps "$out" "$stripped"
  echo "$stripped"
}

do_plan() {
  local ver="$1"
  [ -n "$ver" ] || die "用法: $0 plan v3.6.3"
  local f; f=$(do_download "$ver" | tail -1)
  sec "服务端预演（不改集群）"
  kubectl apply -n "$NS" --server-side --force-conflicts --dry-run=server -f "$f" 2>&1 \
    | tail -20 | sed 's/^/  /'
  echo
  warn "预演里的 last-applied-configuration 迁移警告是 non-fatal，可忽略"
}

do_apply() {
  local ver="$1"
  [ -n "$ver" ] || die "用法: $0 apply v3.6.3"
  local from; from=$(current_version)
  [ "$from" = "$ver" ] && { ok "已经是 ${ver}，无需升级"; return 0; }

  local bk; bk=$(do_backup | tail -1)
  local f; f=$(do_download "$ver" | tail -1)

  sec "正式 apply（必须 --server-side：CRD 超 256KB annotation 上限）"
  local out applied errs
  out=$(kubectl apply -n "$NS" --server-side --force-conflicts -f "$f" 2>&1) || die "apply 失败：$(echo "$out" | tail -5)"
  # server-side apply 的成功标记是 serverside-applied，不是 configured —— 统计别写错
  applied=$(echo "$out" | grep -cE "serverside-applied|created|configured|unchanged" || true)
  errs=$(echo "$out" | grep -icE "^error|apply failed" || true)
  ok "已提交 ${applied} 个资源对象（错误行 ${errs}）"
  # 注意：grep -v 在全部行都被过滤掉时返回 1，配合 set -o pipefail 会误杀脚本，
  # 末尾必须兜一个 true。
  { echo "$out" | grep -vE "serverside-applied|created|configured|unchanged" \
    | grep -vE "^Warning: failed to migrate kubectl.kubernetes.io/last-applied-configuration" \
    | head -10 | sed 's/^/    /' ; } || true

  sec "等组件滚动"
  for d in argocd-server argocd-repo-server argocd-applicationset-controller \
           argocd-notifications-controller argocd-dex-server argocd-redis; do
    printf "  %-38s " "$d"
    kubectl -n "$NS" rollout status "deploy/$d" --timeout=240s 2>&1 | tail -1
  done
  printf "  %-38s " "sts/argocd-application-controller"
  kubectl -n "$NS" rollout status sts/argocd-application-controller --timeout=240s 2>&1 | tail -1

  # 兜底：确保三个 CM 的自定义 data 还在（防止清单结构变化导致剥离失效）
  sec "校验自定义配置是否完好"
  local before after
  before=$(python3 -c "import yaml;print(len((yaml.safe_load(open('$bk/cm-argocd-rbac-cm.yaml')).get('data') or {}).get('policy.csv','')))")
  after=$(kubectl -n "$NS" get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}' | wc -c)
  if [ "$after" -lt 10 ] && [ "$before" -gt 10 ]; then
    warn "policy.csv 被清空了，从备份恢复"
    kubectl -n "$NS" patch cm argocd-rbac-cm --type merge \
      -p "$(python3 -c "import yaml,json;print(json.dumps({'data':yaml.safe_load(open('$bk/cm-argocd-rbac-cm.yaml'))['data']},ensure_ascii=False))")"
    kubectl -n "$NS" rollout restart deploy/argocd-server >/dev/null
    kubectl -n "$NS" rollout restart sts/argocd-application-controller >/dev/null
  else
    ok "policy.csv 完好（${after} 字节）"
  fi

  do_verify
  sec "完成"
  echo "  ${from} → ${ver}"
  echo "  备份: $bk"
  echo "  回滚: $0 rollback"
}

do_rollback() {
  local bk; bk=$(ls -d "${BACKUP_ROOT}"/argocd-backup-* 2>/dev/null | sort | tail -1)
  [ -n "$bk" ] || die "找不到备份目录"
  sec "从 $bk 回滚"
  local ver; ver=$(kubectl -n "$NS" get deploy argocd-server -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/.*://')
  warn "当前是 $ver；回滚会重新 apply 备份文件，但不会自动降级镜像"
  echo "  完整回滚需要：重新 apply 旧版本的 install.yaml，然后"
  echo "    kubectl apply -f $bk/cm-argocd-cm.yaml"
  echo "    kubectl apply -f $bk/cm-argocd-rbac-cm.yaml"
  echo "    kubectl apply -f $bk/cm-argocd-cmd-params-cm.yaml"
  echo "    kubectl apply -f $bk/resources.yaml"
}

do_verify() {
  sec "升级后体检"
  local url="${ARGO_URL:-http://127.0.0.1:30080}"
  echo "  --- 版本 ---"
  printf "    %s/api/version -> " "$url"
  curl -s --max-time 10 "$url/api/version" 2>/dev/null || echo "(不通，检查 ARGO_URL 或 NodePort)"
  echo
  echo "  --- Pod ---"
  kubectl -n "$NS" get pods --no-headers | sed 's/^/    /'
  echo "  --- Application ---"
  kubectl -n "$NS" get application -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status' | sed 's/^/    /'
  echo "  --- 自定义配置 ---"
  printf "    policy.csv       %s 字节\n" "$(kubectl -n "$NS" get cm argocd-rbac-cm -o jsonpath='{.data.policy\.csv}' | wc -c)"
  printf "    policy.default   %s\n" "$(kubectl -n "$NS" get cm argocd-rbac-cm -o jsonpath='{.data.policy\.default}')"
  printf "    scopes           %s\n" "$(kubectl -n "$NS" get cm argocd-rbac-cm -o jsonpath='{.data.scopes}')"
  printf "    dex.config       %s 字符\n" "$(kubectl -n "$NS" get cm argocd-cm -o jsonpath='{.data.dex\.config}' | wc -c)"
  printf "    server.insecure  %s\n" "$(kubectl -n "$NS" get cm argocd-cmd-params-cm -o jsonpath='{.data.server\.insecure}')"
  echo "  --- 中文代理层（nginx 硬编码了 server 的 ClusterIP，升级后必须一致）---"
  printf "    nginx 里的 upstream : %s\n" "$(kubectl -n "$NS" get cm argocd-zh-proxy -o jsonpath='{.data.nginx\.conf}' 2>/dev/null | grep -m1 proxy_pass | tr -s ' ')"
  printf "    server 实际 ClusterIP: %s\n" "$(kubectl -n "$NS" get svc argocd-server -o jsonpath='{.spec.clusterIP}')"
}

case "${1:-}" in
  check)    do_check ;;
  plan)     do_plan "$TARGET" ;;
  apply)    do_apply "$TARGET" ;;
  rollback) do_rollback ;;
  verify)   do_verify ;;
  *) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//' ;;
esac