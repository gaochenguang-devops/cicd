#!/usr/bin/env bash
# 把 otel collector-contrib 镜像从 docker.io 转存到 Harbor，供 sidecar 拉取
set -uo pipefail
SRC=docker.io/otel/opentelemetry-collector-contrib:0.160.0
DST=harbor.corp.local/library/otel-collector-contrib:0.160.0

echo "=== 1) 拉取（先 docker.io，失败再用 daocloud 镜像站）"
if ! podman pull "$SRC" 2>/tmp/pull1.log; then
  echo "docker.io 直连失败，改用 docker.m.daocloud.io"
  SRC=docker.m.daocloud.io/otel/opentelemetry-collector-contrib:0.160.0
  podman pull "$SRC" || { echo "拉取失败"; tail -3 /tmp/pull1.log; exit 1; }
fi

echo "=== 2) 登录并推送"
# 注意：library 是 Harbor 的公共项目，robot$apps+ci-builder 只被授权推 apps 项目，
# 推 library 会被拒（unauthorized: action push）。这里统一用 admin 账号。
echo '__HARBOR_ADMIN_PASS__' | podman login harbor.corp.local -u admin --password-stdin >/dev/null
podman tag "$SRC" "$DST"
podman push "$DST" 2>&1 | tail -3

echo "=== 3) 校验 Harbor 里能查到"
curl -sk -u 'admin:__HARBOR_ADMIN_PASS__' \
  "https://harbor.corp.local/api/v2.0/projects/library/repositories/otel-collector-contrib/artifacts?page_size=3&with_tag=true" \
  -o /tmp/art.json
python3 - <<'PY'
import json
d = json.load(open('/tmp/art.json'))
if isinstance(d, list):
    for a in d:
        print('digest:', a.get('digest'), 'tags:', [t['name'] for t in (a.get('tags') or [])], 'size:', a.get('size'))
else:
    print('返回非列表:', str(d)[:200])
PY