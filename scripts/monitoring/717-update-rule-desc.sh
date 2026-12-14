#!/usr/bin/env bash
# 更新 AlertmanagerNotifyFailing 的描述（不再指向已废弃的 aiops:8095）
set -uo pipefail
D=/root/mon-verify
kubectl -n monitoring get cm prometheus-rules -o jsonpath='{.data.corp-rules\.yml}' > $D/rules.yml
cp $D/rules.yml /root/mon-backup/rules.yml.$(date +%H%M%S)
python3 - <<'EOF'
p='/root/mon-verify/rules.yml'
s=open(p).read()
old='description: "规则在响但消息送不到人 = 等于没告警。按 integration 先看是哪个出口：webhook 类是 route.receiver 指向的地址不可达（本环境当前是 aiops → 192.168.200.12:8095，实测该端口无监听）；wechat/dingtalk 类是 bridge Pod 没起或机器人 webhook 失效。修好后用 amtool alert add 造一条测试告警验证端到端。"'
new='description: "规则在响但消息送不到人 = 等于没告警。当前 route.receiver=dingtalk-ops → dingtalk-bridge.monitoring:8080（含钉钉机器人与邮件两个出口）。按 integration 定位：webhook 类是接收地址不可达或 token 错（2026-12-12 之前指向从未部署的 aiops:8095，已切走）；wechat/dingtalk 类是 bridge Pod 没起、机器人 webhook 失效或被限流。修好后造一条测试告警验证端到端。"'
assert old in s, "描述未匹配"
open(p,'w').write(s.replace(old,new))
print("  描述已更新")
EOF
kubectl -n monitoring create cm prometheus-rules --from-file=corp-rules.yml=$D/rules.yml --dry-run=client -o yaml | kubectl apply -f -
echo "  等 ConfigMap 同步到 Pod（60s）..."
sleep 60
kubectl -n monitoring exec deploy/prometheus -c prometheus -- kill -HUP 1
sleep 8
kubectl -n monitoring logs deploy/prometheus -c prometheus --tail=5 | grep -iE "completed loading|error" | tail -2
echo "=== 规则是否被识别 ==="
kubectl get --raw "/api/v1/namespaces/monitoring/services/http:prometheus:9090/proxy/api/v1/rules" \
 | python3 -c '
import sys,json
for g in json.load(sys.stdin)["data"]["groups"]:
    if g["name"]=="observability-self":
        for r in g["rules"]:
            if r["name"]=="AlertmanagerNotifyFailing":
                print("  desc:",r["annotations"]["description"][:60],"...")'