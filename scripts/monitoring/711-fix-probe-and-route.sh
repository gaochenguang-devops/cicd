#!/usr/bin/env bash
# 第一步：摘掉已删除站点的黑盒探测目标 + 修通知路由
set -uo pipefail
D=/root/mon-verify; B=/root/mon-backup; mkdir -p $B
TS=$(date +%H%M%S)

# ---------- 备份 ----------
kubectl -n monitoring get cm prometheus-config    -o yaml > $B/prometheus-config.$TS.yaml
kubectl -n monitoring get cm alertmanager-config  -o yaml > $B/alertmanager-config.$TS.yaml
echo "备份: $B/*.$TS.yaml"

# ---------- 1. prometheus.yml 去掉 podinfo ----------
kubectl -n monitoring get cm prometheus-config -o jsonpath='{.data.prometheus\.yml}' > $D/prometheus.yaml
BEFORE=$(grep -c "corp.local/" $D/prometheus.yaml)
python3 - <<'EOF'
p='/root/mon-verify/prometheus.yaml'
s=open(p).read()
s2=s.replace("          - https://podinfo.corp.local/\n","")
s2=s2.replace("          - https://webapp.corp.local/\n","")
open(p,'w').write(s2)
print("  删除 podinfo/webapp 行数:", s.count("podinfo.corp.local")+s.count("webapp.corp.local"))
EOF
grep -c "podinfo\|webapp" $D/prometheus.yaml || echo "  已无 podinfo/webapp"

kubectl -n monitoring create cm prometheus-config --from-file=prometheus.yml=$D/prometheus.yaml \
  --dry-run=client -o yaml | kubectl apply -f -
echo "  prometheus-config 已更新；blackbox 目标数 $(grep -c 'https://' $D/prometheus.yaml)"

# ---------- 2. Alertmanager 路由改到 dingtalk-ops ----------
kubectl -n monitoring get cm alertmanager-config -o jsonpath='{.data.alertmanager\.yml}' > $D/am.yml
python3 - <<'EOF'
p='/root/mon-verify/am.yml'
s=open(p).read()
# route 顶层 receiver
s=s.replace("""route:
  # 主线：所有告警先给 AI 网关研判，再由网关回推钉钉（模型故障时网关自动原样转发兜底）
  receiver: aiops""","""route:
  # 2026-12-12 修正：原先指向 aiops（http://192.168.200.12:8095/alert?token=${AIOPS_TOKEN}），
  # 但该网关从未部署、8095 无监听、token 也没替换成真值 —— 结果是 100% 通知失败
  # （AlertmanagerNotifyFailing 就是这么来的，告警等于全部静默丢弃）。
  # 现在直接送本地 dingtalk-bridge（实测 errcode=0 + 邮件 OK），AI 研判链路等真上线再切回。
  receiver: dingtalk-ops""")
s=s.replace("""    - matchers: ['severity="critical"']
      receiver: aiops""","""    - matchers: ['severity="critical"']
      receiver: dingtalk-ops""")
s=s.replace("""  # 主线 receiver：告警先进 AI 网关（异步入队 202），研判结论由网关回推 dingtalk-bridge""","""  # 【未启用】AI 研判网关：代码/部署都不存在，保留定义仅作历史记录，不要接进 route。
  # 启用前必须：①部署 8095 服务 ②把 ${AIOPS_TOKEN} 换成真值（Alertmanager 不展开环境变量）""")
open(p,'w').write(s)
print("  route.receiver 现在 =", [l.strip() for l in s.splitlines() if l.strip().startswith("receiver:")][:2])
EOF

kubectl -n monitoring create cm alertmanager-config --from-file=alertmanager.yml=$D/am.yml \
  --dry-run=client -o yaml | kubectl apply -f -

# ---------- 3. 热重载 ----------
echo "=== 重载 Prometheus / Alertmanager ==="
kubectl -n monitoring exec deploy/prometheus -- kill -HUP 1 2>/dev/null && echo "  prometheus SIGHUP 已发"
kubectl -n monitoring exec deploy/alertmanager -- kill -HUP 1 2>/dev/null && echo "  alertmanager SIGHUP 已发"
sleep 8
echo "--- prometheus 日志 ---"
kubectl -n monitoring logs deploy/prometheus --tail=6 | grep -i "config\|error" | tail -4
echo "--- alertmanager 日志 ---"
kubectl -n monitoring logs deploy/alertmanager --tail=8 | tail -6