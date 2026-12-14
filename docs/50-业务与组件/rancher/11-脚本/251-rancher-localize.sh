#!/usr/bin/env bash
# =============================================================================
# 251-rancher-localize.sh —— Rancher 2.13 Dashboard 本地化 + 界面汉化
#
# 背景（很重要）：
#   Rancher 从 2.12 起把 Dashboard 从镜像里拆了出去，改为运行时从
#   releases.rancher.com 动态拉取。setting `ui-dashboard-index` 默认指向
#   https://releases.rancher.com/dashboard/release-2.13/index.html
#
#   后果：能打开 Rancher 的浏览器必须同时能访问公网 CDN。
#   纯内网环境会看到空白页（HTML 外壳出来了，JS 拉不下来）。
#
# 本脚本做两件事：
#   1) 把整个 Dashboard（index.html + 155 个 chunk + fonts/img 共 331 个文件）
#      下载下来挂进 Rancher 容器，通过 /assets/local-dashboard/ 同源提供；
#   2) 把 UI 语言设为简体中文（写入服务端 userpreference）。
#
# 为什么必须"同源"而不是另起一个 nginx：
#   - Rancher 页面是 https://IP:32118，若 Dashboard 从 http://IP:8080 加载，
#     浏览器会按混合内容直接拦截；
#   - 即便同协议，Dashboard 的 API 调用走相对路径 /v3，换端口就打到错误 origin。
#   所以只能让 Rancher 自己把静态文件吐出来。
#
# 为什么文件名改成 ui.html：
#   Rancher 的静态服务对 index.html 做目录重定向（301 -> ./），
#   请求 /assets/local-dashboard/index.html 拿不到内容。换成 ui.html 即可。
#
# 用法：
#   ./251-rancher-localize.sh check      # 体检
#   ./251-rancher-localize.sh localize   # 本地化 Dashboard
#   ./251-rancher-localize.sh i18n       # 汉化（中文）
#   ./251-rancher-localize.sh verify     # 验证
#   ./251-rancher-localize.sh rollback   # 回退到官方 CDN
# =============================================================================
set -euo pipefail

NODE_IP="${NODE_IP:-192.168.200.12}"
NAMESPACE="${NAMESPACE:-cattle-system}"
RELEASE="${RELEASE:-rancher}"
BOOTSTRAP_PASSWORD="${BOOTSTRAP_PASSWORD:-__RANCHER_ADMIN_PASS__}"
DASH_VER="${DASH_VER:-release-2.13}"
CDN="https://releases.rancher.com/dashboard/${DASH_VER}"
LOCAL_DIR="${LOCAL_DIR:-/opt/rancher-ui}"     # 宿主机持久化目录
MOUNT_PATH="/usr/share/rancher/ui/assets/local-dashboard"
ADMIN_USER_ID="${ADMIN_USER_ID:-}"            # 留空则自动查询

C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YLW=$'\033[33m'; C_CYN=$'\033[36m'; C_RST=$'\033[0m'
ok()   { echo "${C_GRN}[OK]${C_RST}   $*"; }
warn() { echo "${C_YLW}[WARN]${C_RST} $*"; }
err()  { echo "${C_RED}[FAIL]${C_RST} $*"; }
info() { echo "${C_CYN}[INFO]${C_RST} $*"; }

node_port() { kubectl -n "$NAMESPACE" get svc rancher -o jsonpath='{.spec.ports[?(@.port==443)].nodePort}'; }
base_url()  { echo "https://127.0.0.1:$(node_port)"; }

api_token() {
  curl -sk -X POST "$(base_url)/v3-public/localProviders/local?action=login" \
    -H 'Content-Type: application/json' \
    -d "{\"username\":\"admin\",\"password\":\"${BOOTSTRAP_PASSWORD}\",\"responseType\":\"json\"}" \
    --max-time 40 \
    | python3 -c 'import sys,json;print(json.load(sys.stdin).get("token",""))'
}

# =============================================================================
do_check() {
  info "===== 1. 服务器能否访问官方 CDN（本地化需要先下载）====="
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 25 "${CDN}/index.html" || echo 000)
  if [ "$code" = "200" ]; then ok "CDN 可达（HTTP 200）"
  else err "CDN 不可达（HTTP ${code}）——本地化无法进行，请先解决出网或改用离线包"; fi

  info "===== 2. 当前 ui-dashboard-index 设置 ====="
  local tk; tk=$(api_token)
  [ -z "$tk" ] && { err "登录失败，检查密码"; return 1; }
  curl -sk -H "Authorization: Bearer $tk" "$(base_url)/v3/settings/ui-dashboard-index" \
    | python3 -c 'import sys,json;print("       ", json.load(sys.stdin).get("value"))'

  info "===== 3. 是否已本地化 ====="
  if [ -d "$LOCAL_DIR" ] && [ -f "$LOCAL_DIR/ui.html" ]; then
    ok "已存在 ${LOCAL_DIR}（$(find "$LOCAL_DIR" -type f | wc -l) 个文件，$(du -sh "$LOCAL_DIR" | cut -f1)）"
  else
    warn "尚未本地化"
  fi

  info "===== 4. 挂载是否已生效 ====="
  kubectl -n "$NAMESPACE" get deploy "$RELEASE" \
    -o jsonpath='{range .spec.template.spec.containers[0].volumeMounts[*]}{.name} -> {.mountPath}{"\n"}{end}' \
    | sed 's/^/       /'

  info "===== 5. 当前语言偏好 ====="
  local uid; uid="${ADMIN_USER_ID:-$(curl -sk -H "Authorization: Bearer $tk" "$(base_url)/v3/users?username=admin" | python3 -c 'import sys,json;print(json.load(sys.stdin)["data"][0]["id"])')}"
  curl -sk -H "Authorization: Bearer $tk" "$(base_url)/v1/userpreferences/${uid}" \
    | python3 -c 'import sys,json;print("       userpreference.data =", json.dumps(json.load(sys.stdin).get("data"), ensure_ascii=False))'
}

# =============================================================================
# localize —— 下载整套 Dashboard 并挂进 Rancher 容器
# =============================================================================
do_localize() {
  info "===== 1. 下载 index.html 与两个主包 ====="
  rm -rf "${LOCAL_DIR}.tmp"
  mkdir -p "${LOCAL_DIR}.tmp/js"
  cd "${LOCAL_DIR}.tmp"
  curl -s --max-time 60 "${CDN}/index.html" -o index.html
  curl -s --max-time 60 "${CDN}/favicon.png" -o favicon.png

  info "===== 2. 解析 webpack 分包映射，下载全部 chunk ====="
  # index.html 里引用的两个主包文件名（带 hash，随版本变化，必须动态解析）
  local vendors main
  vendors=$(grep -oE 'js/chunk-vendors\.[0-9a-f]+\.js' index.html | head -1)
  main=$(grep -oE 'js/index\.[0-9a-f]+\.js' index.html | head -1)
  echo "       主包: ${vendors} / ${main}"
  curl -s --max-time 180 "${CDN}/${vendors}" -o "${vendors}"
  curl -s --max-time 180 "${CDN}/${main}" -o "${main}"

  # 从主包里解析 chunk 命名映射与 hash 映射
  python3 - "$main" <<'PY' > /tmp/rancher_chunk_urls.txt
import re, sys
s = open(sys.argv[1], encoding='utf-8', errors='ignore').read()

# 命名映射：.u=e=>"js/"+({304:"dialog54",...}[e]||e)+"."+{7:"582daf50",...}[e]+".js"
i = s.find('.u=e=>"js/"+(')
name_map = {}
if i > 0:
    seg = s[i:i+8000]
    nm = re.search(r'\((\{[^{}]*\})\[e\]', seg)
    if nm:
        name_map = dict(re.findall(r'(\d+):"([^"]+)"', nm.group(1)))

# hash 映射：取最长的 {id:"hash"} 结构
best = None
for m in re.finditer(r'\{((?:\d+:"[0-9a-f]{6,12}",?){5,})\}', s):
    if best is None or len(m.group(1)) > len(best.group(1)):
        best = m
hash_map = dict(re.findall(r'(\d+):"([0-9a-f]+)"', best.group(1))) if best else {}

for cid, h in hash_map.items():
    print("js/%s.%s.js" % (name_map.get(cid, cid), h))
PY
  local n; n=$(wc -l < /tmp/rancher_chunk_urls.txt)
  info "       待下载 chunk: ${n} 个"
  cat /tmp/rancher_chunk_urls.txt | xargs -P 12 -I{} sh -c "curl -s --max-time 60 -o '{}' '${CDN}/{}'"

  info "===== 3. 下载字体与图片资源 ====="
  grep -ohE '(img|assets|fonts)/[A-Za-z0-9._-]+\.(svg|png|jpg|jpeg|gif|webp|woff2?|ttf|eot)' js/*.js 2>/dev/null \
    | sort -u > /tmp/rancher_asset_paths.txt
  while read -r p; do mkdir -p "$(dirname "$p")"; done < /tmp/rancher_asset_paths.txt
  cat /tmp/rancher_asset_paths.txt | xargs -P 14 -I{} sh -c "curl -s --max-time 45 -o '{}' '${CDN}/{}'"
  info "       静态资源: $(wc -l < /tmp/rancher_asset_paths.txt) 个"

  info "===== 4. 改写路径（关键）====="
  # 4.1 index.html -> ui.html：避开 Rancher 对 index.html 的目录 301 重定向
  cp index.html ui.html
  # 4.2 index.html 里的绝对 CDN 地址改成相对路径
  sed -i "s#${CDN%/}/#./#g" ui.html
  # 4.3 publicPath 改成同源子树，chunk 才会从 /assets/local-dashboard/js/ 拉
  sed -i "s#\.p=\"${CDN%/}/\"#.p=\"/assets/local-dashboard/\"#" "${main}"
  echo "       index.html 引用: $(grep -oE 'src="[^"]*"' ui.html | head -2 | tr '\n' ' ')"
  echo "       publicPath     : $(grep -oE '\.p="[^"]*"' "${main}" | sort -u)"

  info "===== 5. 落地到宿主机持久化目录 ====="
  cd /
  rm -rf "$LOCAL_DIR"
  mv "${LOCAL_DIR}.tmp" "$LOCAL_DIR"
  rm -f "$LOCAL_DIR/index.html.orig"
  ok "${LOCAL_DIR}: $(find "$LOCAL_DIR" -type f | wc -l) 个文件，$(du -sh "$LOCAL_DIR" | cut -f1)"

  info "===== 6. 挂载进 Rancher Pod（hostPath，Pod 重启不丢）====="
  kubectl -n "$NAMESPACE" get deploy "$RELEASE" -o yaml > "/root/rancher-deploy-backup-$(date +%Y%m%d-%H%M%S).yaml"
  kubectl -n "$NAMESPACE" patch deploy "$RELEASE" --type=strategic -p "{
    \"spec\":{\"template\":{\"spec\":{
      \"volumes\":[{\"name\":\"local-dashboard\",\"hostPath\":{\"path\":\"${LOCAL_DIR}\",\"type\":\"Directory\"}}],
      \"containers\":[{\"name\":\"rancher\",\"volumeMounts\":[
        {\"name\":\"local-dashboard\",\"mountPath\":\"${MOUNT_PATH}\",\"readOnly\":true}
      ]}]
    }}}}"
  kubectl -n "$NAMESPACE" rollout status deploy/"$RELEASE" --timeout=300s

  info "===== 7. 切换 ui-dashboard-index 指向本地 ====="
  local tk np; tk=$(api_token); np=$(node_port)
  curl -sk -X PUT -H "Authorization: Bearer ${tk}" -H 'Content-Type: application/json' \
    "$(base_url)/v3/settings/ui-dashboard-index" \
    -d "{\"value\":\"https://${NODE_IP}:${np}/assets/local-dashboard/ui.html\"}" \
    | python3 -c 'import sys,json;d=json.load(sys.stdin);print("       ->", d.get("value"))'

  echo
  ok "Dashboard 已本地化：https://${NODE_IP}:${np}/  （不再依赖公网 CDN）"
}

# =============================================================================
# i18n —— 汉化
#
# 三条路都不行，只有第三条可用：
#   1) 浏览器语言：Dashboard 的 i18n init 只读 prefs，不读 navigator.language，
#      所以中文系统浏览器打开依旧是英文；
#   2) 页面左下角语言选择器：只写当前浏览器的本地偏好，换浏览器/清缓存就回英文；
#   3) 服务端 userpreference：PUT /v1/userpreferences/<userId>
#      body {"data":{"locale":"zh-hans"}}，跨浏览器持久 —— 用这个。
#
# 另外 Dashboard 只打包了 en-us 与 zh-hans 两种语言
# （代码里 available:["en-us","zh-hans"]），不存在"缺中文包"的问题。
# =============================================================================
do_i18n() {
  local tk uid
  tk=$(api_token); [ -z "$tk" ] && { err "登录失败"; return 1; }
  if [ -n "$ADMIN_USER_ID" ]; then
    uid="$ADMIN_USER_ID"
  else
    uid=$(curl -sk -H "Authorization: Bearer $tk" "$(base_url)/v3/users?username=admin" \
          | python3 -c 'import sys,json;print(json.load(sys.stdin)["data"][0]["id"])')
  fi
  info "admin 用户 id: ${uid}"

  info "===== 写入 locale=zh-hans ====="
  curl -sk -X PUT -H "Authorization: Bearer ${tk}" -H 'Content-Type: application/json' \
    "$(base_url)/v1/userpreferences/${uid}" \
    -d '{"data":{"locale":"zh-hans"}}' \
    | python3 -c 'import sys,json;d=json.load(sys.stdin);print("       返回:", json.dumps(d.get("data"), ensure_ascii=False), "| err:", d.get("code"))'

  info "===== 回读确认 ====="
  curl -sk -H "Authorization: Bearer ${tk}" "$(base_url)/v1/userpreferences/${uid}" \
    | python3 -c 'import sys,json;print("       data =", json.dumps(json.load(sys.stdin).get("data"), ensure_ascii=False))'

  ok "汉化完成：admin 登录后界面为简体中文（登录页本身固定英文，属正常）"
}

# =============================================================================
do_verify() {
  local np base tk
  np=$(node_port); base="$(base_url)"; tk=$(api_token)

  info "===== 1. Dashboard 本地资源 ====="
  for p in /assets/local-dashboard/ui.html \
           /assets/local-dashboard/js/index.722aab92.js \
           /assets/local-dashboard/fonts/icons.9b992cb9.woff \
           /translations/zh-hans.json; do
    printf "       %-52s -> %s\n" "$p" "$(curl -sk -o /dev/null -w '%{http_code}' --max-time 20 "${base}${p}")"
  done

  info "===== 2. 关键设置 ====="
  for s in server-version server-url ui-dashboard-index; do
    printf "       %-20s = %s\n" "$s" \
      "$(curl -sk -H "Authorization: Bearer $tk" "${base}/v3/settings/$s" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("value"))')"
  done

  info "===== 3. 语言偏好 ====="
  local uid
  uid=$(curl -sk -H "Authorization: Bearer $tk" "${base}/v3/users?username=admin" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["data"][0]["id"])')
  curl -sk -H "Authorization: Bearer $tk" "${base}/v1/userpreferences/${uid}" \
    | python3 -c 'import sys,json;print("       ", json.dumps(json.load(sys.stdin).get("data"), ensure_ascii=False))'

  info "===== 4. 容器内挂载 ====="
  local pod; pod=$(kubectl -n "$NAMESPACE" get pods -l app=rancher -o jsonpath='{.items[0].metadata.name}')
  kubectl -n "$NAMESPACE" exec "$pod" -- sh -c "ls ${MOUNT_PATH} 2>/dev/null | head -5" | sed 's/^/       /' || warn "挂载目录不存在"

  info "===== 5. Pod 资源占用 ====="
  kubectl -n "$NAMESPACE" top pod -l app=rancher --no-headers 2>/dev/null | sed 's/^/       /'
}

# =============================================================================
do_rollback() {
  warn "回退到官方 CDN（需要浏览器能出网）"
  local tk np; tk=$(api_token); np=$(node_port)
  curl -sk -X PUT -H "Authorization: Bearer ${tk}" -H 'Content-Type: application/json' \
    "$(base_url)/v3/settings/ui-dashboard-index" \
    -d "{\"value\":\"${CDN}/index.html\"}" \
    | python3 -c 'import sys,json;print("       ->", json.load(sys.stdin).get("value"))'
  warn "如需彻底移除挂载：kubectl -n ${NAMESPACE} patch deploy ${RELEASE} --type=json -p \
'[{\"op\":\"remove\",\"path\":\"/spec/template/spec/containers/0/volumeMounts/0\"}]'"
}

case "${1:-check}" in
  check)    do_check ;;
  localize) do_localize ;;
  i18n)     do_i18n ;;
  verify)   do_verify ;;
  rollback) do_rollback ;;
  *) echo "用法: $0 {check|localize|i18n|verify|rollback}"; exit 1 ;;
esac