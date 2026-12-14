#!/usr/bin/env bash
# ArgoCD 用 demo-maven 仓库的 Helm chart 部署应用（幂等，可重复跑）
#
# 用法：
#   bash 240-argocd-helm-deploy.sh            # 全流程：注册仓库 -> 建 ns -> 建 Application -> 等就绪
#   bash 240-argocd-helm-deploy.sh status     # 只看状态
#   bash 240-argocd-helm-deploy.sh tag 1.0.65-1125220f4d83   # 改镜像版本并等滚动完成
#   bash 240-argocd-helm-deploy.sh down       # 删 Application（连带删资源）
set -uo pipefail

GL="http://192.168.200.12"
APP="maven-helm-dev"
NS="maven-gitops"
REPO="$GL/root/demo-maven.git"

# 期望的镜像版本，可用 `tag` 子命令覆盖后重跑
WANT_TAG="${WANT_TAG:-1.0.66-1125220f4d83}"

status() {
  echo "===== Application ====="
  kubectl -n argocd get application "$APP" \
    -o custom-columns='NAME:.metadata.name,PROJECT:.spec.project,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision' 2>/dev/null \
    || echo "  (Application 不存在)"
  echo "===== 资源 ====="
  kubectl -n "$NS" get deploy,svc,pod -o wide 2>/dev/null || echo "  (命名空间 $NS 不存在)"
  echo "===== 参数 ====="
  kubectl -n argocd get application "$APP" -o json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin); s=d["spec"]["source"]
print("  repo    :", s["repoURL"])
print("  revision:", s["targetRevision"])
print("  path    :", s["path"])
print("  values  :", s["helm"].get("valueFiles"))
for p in s["helm"].get("parameters",[]): print("  param   :", p["name"], "=", p["value"])
print("  dest ns :", d["spec"]["destination"]["namespace"])
'
}

case "${1:-all}" in
status)
  status
  exit 0
  ;;
tag)
  if [ -z "${2:-}" ]; then echo "用法: $0 tag <镜像tag>"; exit 1; fi
  echo "===== 改 image.tag -> $2 ====="
  kubectl -n argocd patch application "$APP" --type=json \
    -p "[{\"op\":\"replace\",\"path\":\"/spec/source/helm/parameters/0/value\",\"value\":\"$2\"}]"
  kubectl -n argocd annotate application "$APP" argocd.argoproj.io/refresh=normal --overwrite >/dev/null
  for i in $(seq 1 30); do
    IMG=$(kubectl -n "$NS" get deploy maven-demo -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)
    RDY=$(kubectl -n "$NS" get deploy maven-demo -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
    H=$(kubectl -n argocd get application "$APP" -o jsonpath='{.status.health.status}' 2>/dev/null)
    echo "  [$((i*5))s] ${IMG##*:} ready=$RDY health=$H"
    case "$IMG" in *"$2"*) [ "$RDY" = "1" ] && [ "$H" = "Healthy" ] && break;; esac
    sleep 5
  done
  status
  exit 0
  ;;
down)
  echo "===== 删除 Application（连带资源） ====="
  kubectl -n argocd delete application "$APP" --ignore-not-found --timeout=120s
  kubectl -n "$NS" delete all --all --ignore-not-found >/dev/null 2>&1
  kubectl -n "$NS" get pods 2>/dev/null | sed 's/^/  /' || true
  echo "  命名空间 $NS 保留（里面可能还有手工建的东西，确认后再删）"
  exit 0
  ;;
esac

echo "===== 1. 注册 GitLab 仓库凭据 ====="
# ArgoCD 的仓库凭据是「一个 URL 一个 secret」，不会用 cicd-demo 的凭据自动匹配 demo-maven
kubectl -n argocd create secret generic repo-demo-maven \
  --from-literal=type=git \
  --from-literal=url="$REPO" \
  --from-literal=username=root \
  --from-literal=password="__GITLAB_ROOT_PASS__" \
  --from-literal=project=default \
  --dry-run=client -o yaml \
  | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
  | kubectl apply -f -
echo "  repo-demo-maven -> $REPO"

echo "===== 2. 命名空间与镜像凭据 ====="
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

# 从 dev-app 复制 harbor-regcred。
# 注意：不能直接 `--from-literal=.dockerconfigjson=$(kubectl ... jsonpath)`，
# jsonpath 拿到的是 base64 字符串，--from-literal 会再编码一次，结果是双重编码，
# API server 校验时报 `invalid character 'e' looking for beginning of value`。
# 必须先 base64 -d 解成明文 JSON，再用 --from-file 导入。
if kubectl -n dev-app get secret harbor-regcred >/dev/null 2>&1; then
  TMP=$(mktemp)
  kubectl -n dev-app get secret harbor-regcred -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d > "$TMP"
  if python3 -c 'import json,sys;json.load(open(sys.argv[1]))' "$TMP" 2>/dev/null; then
    kubectl -n "$NS" delete secret harbor-regcred --ignore-not-found >/dev/null 2>&1
    kubectl -n "$NS" create secret generic harbor-regcred \
      --type=kubernetes.io/dockerconfigjson \
      --from-file=.dockerconfigjson="$TMP" >/dev/null
    echo "  harbor-regcred 已导入（JSON 校验通过）"
  else
    echo "  ! dev-app 的 harbor-regcred 解出来不是合法 JSON，跳过；镜像可能拉不下来"
  fi
  rm -f "$TMP"
else
  echo "  ! dev-app 没有 harbor-regcred，私有镜像会拉取失败"
fi

echo "===== 3. 应用 Application 清单 ====="
# 清单在 manifests/argocd/40-application-helm.yaml，这里直接内联等价内容，
# 以便脚本可以独立运行（不依赖仓库路径）。
cat <<EOF | kubectl apply -f -
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: $APP
  namespace: argocd
  labels:
    app: maven-demo
    env: dev
    source-type: helm
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  source:
    repoURL: $REPO
    targetRevision: main
    path: helm/maven-demo
    helm:
      releaseName: maven-demo
      valueFiles:
        - values-dev.yaml
      parameters:
        - name: image.tag
          value: $WANT_TAG
        - name: managedBy
          value: argocd
  destination:
    server: https://kubernetes.default.svc
    namespace: $NS
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ApplyOutOfSyncOnly=true
      - PrunePropagationPolicy=foreground
    retry:
      limit: 3
      backoff:
        duration: 10s
        factor: 2
        maxDuration: 3m
EOF

echo "===== 4. 等同步完成 ====="
for i in $(seq 1 24); do
  S=$(kubectl -n argocd get application "$APP" -o jsonpath='{.status.sync.status}' 2>/dev/null)
  H=$(kubectl -n argocd get application "$APP" -o jsonpath='{.status.health.status}' 2>/dev/null)
  echo "  [$((i*5))s] sync=$S health=$H"
  [ "$S" = "Synced" ] && [ "$H" = "Healthy" ] && break
  sleep 5
done

echo "===== 5. 渲染结果核对 ====="
kubectl -n argocd get application "$APP" -o json | python3 -c '
import json,sys
d=json.load(sys.stdin); s=d.get("status",{})
print("  sync=%s health=%s" % (s.get("sync",{}).get("status"), s.get("health",{}).get("status")))
for r in s.get("resources",[]):
    print("   %-12s %-20s %s" % (r.get("kind"), r.get("name"), r.get("status")))
for c in (s.get("conditions") or [])[:3]:
    print("  !", c.get("type"), (c.get("message") or "")[:110])
'
echo
echo "  Deployment 实际镜像: $(kubectl -n "$NS" get deploy maven-demo -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)"
echo "  managed-by 标签    : $(kubectl -n "$NS" get deploy maven-demo -o jsonpath='{.metadata.labels.managed-by}' 2>/dev/null)"

echo "===== 6. 功能验证 ====="
kubectl -n "$NS" run curl-verify --image=curlimages/curl:8.12.1 --restart=Never --rm -i --quiet \
  --overrides='{"spec":{"containers":[{"name":"curl-verify","image":"curlimages/curl:8.12.1","command":["curl","-s","--max-time","8","http://maven-demo:8080/"],"resources":{"requests":{"cpu":"50m","memory":"64Mi"},"limits":{"cpu":"200m","memory":"128Mi"}}}]}}' 2>/dev/null \
  | sed 's/^/  /'
echo
echo "完成。看状态: bash $0 status"