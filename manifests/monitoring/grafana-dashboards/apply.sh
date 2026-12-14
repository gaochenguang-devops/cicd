#!/usr/bin/env bash
# 把本目录的看板 json 写入 monitoring/grafana-dashboards ConfigMap 并让 Grafana 重载。
# 用法：bash apply.sh   （需本机可 kubectl；必须用 server-side apply，见 README 第 2 节）
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NS=monitoring
CM=grafana-dashboards
TMP="$(mktemp -d)"
OUT="$(mktemp -d)"          # 必须与 TMP 分开：cm.yaml 若落在 TMP 里，会被 --from-file 自己吃成 0B key
trap 'rm -rf "$TMP" "$OUT"' EXIT

# 只取 json，避免把 README.md / apply.sh 塞进 CM（Grafana 会把非 json 当看板解析并报错）
cp "$DIR"/*.json "$TMP"/
N=$(ls "$TMP"/*.json | wc -l)
echo "==> 源目录 $N 个看板"
ls "$TMP" | sed 's/^/    /'

kubectl -n "$NS" create cm "$CM" --from-file="$TMP" --dry-run=client -o yaml > "$OUT/cm.yaml"

# 清掉历史遗留的非 json key（server-side apply 不会删除别的 field manager 留下的 key）
STALE=$(kubectl -n "$NS" get cm "$CM" -o json 2>/dev/null \
  | python3 -c 'import sys,json;print("\n".join(k for k in json.load(sys.stdin).get("data",{}) if not k.endswith(".json")))' || true)
if [ -n "$STALE" ]; then
  echo "  清理遗留 key: $STALE"
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    kubectl -n "$NS" patch cm "$CM" --type=json \
      -p "[{\"op\":\"remove\",\"path\":\"/data/$k\"}]" >/dev/null 2>&1 || true
  done <<< "$STALE"
fi

kubectl apply --server-side --force-conflicts -f "$OUT/cm.yaml"
kubectl -n "$NS" get cm "$CM" -o json \
  | python3 -c 'import sys,json;print("  集群 CM key 数:",len(json.load(sys.stdin)["data"]))'

echo "==> 重启 Grafana 使 provisioning 重新加载"
kubectl -n "$NS" rollout restart deploy/grafana >/dev/null
kubectl -n "$NS" rollout status deploy/grafana --timeout=200s
echo "==> 完成：打开 ${GRAFANA_URL:-https://grafana.corp.local}，看板数应为 $N"
