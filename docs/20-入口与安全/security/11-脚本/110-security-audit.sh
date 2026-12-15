#!/usr/bin/env bash
# 全域安全巡检（六维评分，只读）
#   用法：bash 110-security-audit.sh [--json]
#   输出：六维得分（各 20 分，满分 120）+ 扣分原因清单
# 设计原则：不追求"分数好看"，只回答「现在哪一项在扣分」。
set +e
NODE=${NODE:-127.0.0.1}
JSON=0
[ "${1:-}" = "--json" ] && JSON=1

GAPS=()
add_gap() { GAPS+=("$1"); }

# ---------- 维度 1：暴露面（20） ----------
# 判据：NodePort/LB 服务数。<=3 满分，每多 1 个扣 2 分
np_svc=$(kubectl get svc -A --no-headers 2>/dev/null | awk '$3=="NodePort"{print $1"/"$2}' | sort -u)
np_cnt=$(echo "$np_svc" | grep -c . )
# 分段给分：<=3 满分；4-6 扣 5；7-10 扣 10；11-15 扣 15；更多归零
if   [ "$np_cnt" -le 3 ];  then s_expose=20
elif [ "$np_cnt" -le 6 ];  then s_expose=15
elif [ "$np_cnt" -le 10 ]; then s_expose=10
elif [ "$np_cnt" -le 15 ]; then s_expose=5
else s_expose=0; fi
[ "$np_cnt" -gt 3 ] && add_gap "暴露面：仍有 $np_cnt 个 NodePort 服务（目标 <=3，当前 ${s_expose}/20）"

# ---------- 维度 2：认证（20） ----------
# 判据：7 个关键端点，匿名能读到「数据」（非健康检查/公开发现文档）就扣分
s_auth=20
probe_code() { curl -sk -m 5 -o /dev/null -w '%{http_code}' "$1" 2>/dev/null; }
es_code=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://$NODE:30200/_cat/indices?h=index" 2>/dev/null)
[ "$es_code" = "200" ] && { s_auth=$((s_auth-8)); add_gap "认证：Elasticsearch 30200 匿名可列索引（-8）"; }
es_w=$(curl -s -m 5 -o /dev/null -w '%{http_code}' -X PUT "http://$NODE:30200/audit-probe-tmp" 2>/dev/null)
if [ "$es_w" = "200" ]; then
  s_auth=$((s_auth-4)); add_gap "认证：ES 匿名可创建索引（-4）"
  curl -s -m 5 -X DELETE "http://$NODE:30200/audit-probe-tmp" >/dev/null 2>&1
fi
th=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://$NODE:30097/api/v1/query?query=up" 2>/dev/null)
[ "$th" = "200" ] && { s_auth=$((s_auth-3)); add_gap "认证：Thanos 30097 匿名可查指标（-3）"; }
# 2026-12-15 起 istio-ingressgateway(200) / ingress-nginx(201) 已回收，31738 应返回 000/connection refused。
# 这里改成反向判定：端口若还能通，说明有东西又把入口挂回来了，属于新暴露面。
ig=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://$NODE:31738/healthz" 2>/dev/null)
case "$ig" in
  000|"") : ;;
  *) s_auth=$((s_auth-3)); add_gap "认证：31738 又被监听（应为已回收，现返回 $ig，-3）" ;;
esac
hb=$(curl -s -m 5 "http://$NODE:30090/api/v2.0/projects?public=true" 2>/dev/null | python3 -c 'import json,sys
try: print(len(json.load(sys.stdin)))
except Exception: print(0)')
[ "${hb:-0}" -gt 0 ] && { s_auth=$((s_auth-2)); add_gap "认证：Harbor 有 $hb 个公开项目（-2）"; }
[ "$s_auth" -lt 0 ] && s_auth=0

# ---------- 维度 3：平台（20） ----------
s_plat=20
APISERVER_ARGS=$(ps -ef 2>/dev/null | grep -o 'kube-apiserver .*' | head -1)
echo "$APISERVER_ARGS" | grep -q 'audit-policy-file' || { s_plat=$((s_plat-5)); add_gap "平台：apiserver 未开审计日志（-5）"; }
echo "$APISERVER_ARGS" | grep -q 'encryption-provider-config' || { s_plat=$((s_plat-5)); add_gap "平台：Secret 未加密落 etcd（-5）"; }
ns_total=$(kubectl get ns --no-headers 2>/dev/null | wc -l)
ns_pol=$(kubectl get netpol -A --no-headers 2>/dev/null | awk '{print $1}' | sort -u | wc -l)
# 覆盖率达到 30% 才给分
cov=$(( ns_pol * 100 / (ns_total>0?ns_total:1) ))
[ "$cov" -lt 30 ] && { s_plat=$((s_plat-4)); add_gap "平台：NetworkPolicy 仅覆盖 $ns_pol/$ns_total 个命名空间（-4）"; }
mesh_strict=$(kubectl get peerauthentication -A --no-headers 2>/dev/null | grep -c STRICT)
[ "$mesh_strict" -lt 2 ] && { s_plat=$((s_plat-3)); add_gap "平台：mTLS STRICT 仅 $mesh_strict 个命名空间（-3）"; }
priv=$(kubectl get pod -A -o json 2>/dev/null | python3 -c 'import json,sys;d=json.load(sys.stdin);print(sum(1 for p in d["items"] for c in p["spec"].get("containers",[]) if c.get("securityContext",{}).get("privileged")))' 2>/dev/null)
[ "${priv:-99}" -gt 3 ] && { s_plat=$((s_plat-3)); add_gap "平台：$priv 个 privileged 容器（-3）"; }
[ "$s_plat" -lt 0 ] && s_plat=0

# ---------- 维度 4：供应链（20） ----------
s_supply=20
latest=$(kubectl get pod -A -o json 2>/dev/null | python3 -c 'import json,sys;d=json.load(sys.stdin);print(sum(1 for p in d["items"] for c in p["spec"].get("containers",[]) if c["image"].endswith(":latest") or ":" not in c["image"].split("/")[-1]))' 2>/dev/null)
[ "${latest:-0}" -gt 0 ] && { s_supply=$((s_supply-5)); add_gap "供应链：$latest 个容器用 latest/无 tag（-5）"; }
dh=$(kubectl get pod -A -o json 2>/dev/null | python3 -c 'import json,sys;d=json.load(sys.stdin);print(sum(1 for p in d["items"] for c in p["spec"].get("containers",[]) if c["image"].startswith(("docker.io","index.docker.io")) or "/" not in c["image"].split(":")[0]))' 2>/dev/null)
[ "${dh:-0}" -gt 20 ] && { s_supply=$((s_supply-5)); add_gap "供应链：$dh 个容器直连 docker.io（-5）"; }
pub=$(curl -s -m 5 "http://$NODE:30090/api/v2.0/projects?public=true" 2>/dev/null | python3 -c 'import json,sys
try: print(len(json.load(sys.stdin)))
except Exception: print(0)')
[ "${pub:-0}" -gt 0 ] && { s_supply=$((s_supply-5)); add_gap "供应链：Harbor $pub 个公开项目（-5）"; }
pv=$(curl -s -m 5 -u "${HARBOR_USER:-admin}:${HARBOR_PASS:-}" "http://$NODE:30090/api/v2.0/configurations" 2>/dev/null | grep -o '"prevent_vul":\(true\|false\)')
echo "$pv" | grep -q 'true' || { s_supply=$((s_supply-5)); add_gap "供应链：Harbor 未开启漏洞阻断（-5）"; }
[ "$s_supply" -lt 0 ] && s_supply=0

# ---------- 维度 5：数据（20） ----------
s_data=20
etcd_snap=$(ls /var/backups/etcd/snap-*.db 2>/dev/null | wc -l)
[ "$etcd_snap" -eq 0 ] && { s_data=$((s_data-7)); add_gap "数据：无 etcd 快照（-7）"; }
gl_bak=$(ls /var/opt/gitlab/backups/*.tar 2>/dev/null | wc -l)
[ "$gl_bak" -eq 0 ] && { s_data=$((s_data-7)); add_gap "数据：无 GitLab 备份（-7）"; }
lh_target=$(kubectl -n longhorn-system get setting backup-target -o jsonpath='{.value}' 2>/dev/null)
[ -z "$lh_target" ] && { s_data=$((s_data-6)); add_gap "数据：Longhorn 备份目标为空（-6）"; }
[ "$s_data" -lt 0 ] && s_data=0

# ---------- 维度 6：审计（20） ----------
s_audit=20
[ -f /var/log/kubernetes/audit.log ] || { s_audit=$((s_audit-8)); add_gap "审计：无 apiserver 审计日志文件（-8）"; }
# 登录失败告警（Prometheus 规则里是否有对应表达式）
kubectl get prometheusrule -A -o yaml 2>/dev/null | grep -qiE 'FailedLogin|login_fail|AuthFail' || {
  s_audit=$((s_audit-6)); add_gap "审计：无登录失败告警规则（-6）"; }
# 历史索引是否设了 write block（防篡改锚点）
blk=$(curl -s -m 5 "http://$NODE:30200/k8s-logs-*/_settings/index.blocks.write" 2>/dev/null | grep -c 'true')
[ "${blk:-0}" -eq 0 ] && { s_audit=$((s_audit-6)); add_gap "审计：历史日志索引未做只读保护（-6）"; }
[ "$s_audit" -lt 0 ] && s_audit=0

# ---------- 汇总 ----------
total=$((s_expose + s_auth + s_plat + s_supply + s_data + s_audit))
if [ $total -ge 100 ]; then grade="A（可控）"
elif [ $total -ge 80 ]; then grade="B（有缺口）"
elif [ $total -ge 60 ]; then grade="C（风险明显）"
else grade="D（高危）"; fi

if [ "$JSON" = "1" ]; then
  printf '{"total":%d,"grade":"%s","dims":{"expose":%d,"auth":%d,"platform":%d,"supply":%d,"data":%d,"audit":%d},"gaps":[' "$total" "$grade" "$s_expose" "$s_auth" "$s_plat" "$s_supply" "$s_data" "$s_audit"
  first=1
  for g in "${GAPS[@]:-}"; do
    [ -z "$g" ] && continue
    [ $first -eq 0 ] && printf ','
    printf '"%s"' "$(echo "$g" | sed 's/"/\\"/g')"
    first=0
  done
  printf ']}\n'
  exit 0
fi

cat <<EOF
============================================================
 全域安全巡检  $(date '+%F %T')
============================================================
 暴露面   ${s_expose}/20    NodePort 服务 ${np_cnt} 个
 认证     ${s_auth}/20     关键端点匿名可读性
 平台     ${s_plat}/20     审计/加密/网络策略/mTLS/特权容器
 供应链   ${s_supply}/20   镜像 tag、来源、公开项目、漏洞阻断
 数据     ${s_data}/20     备份与快照
 审计     ${s_audit}/20    审计日志、登录告警、日志防篡改
------------------------------------------------------------
 合计     ${total}/120   评级 ${grade}
============================================================
扣分项（按影响排序）：
EOF
if [ ${#GAPS[@]} -eq 0 ]; then echo "  （无）"; else
  for g in "${GAPS[@]}"; do echo "  - $g"; done
fi
echo
echo "提示：本脚本只读；唯一写操作是维二里建/删一个 audit-probe-tmp 测试索引。"