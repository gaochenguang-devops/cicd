#!/usr/bin/env bash
# 监控栈一条命令自检：target 数、告警条数、看板数
set -uo pipefail

PROM=$(kubectl -n monitoring get svc prometheus -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}' 2>/dev/null)
if [ -z "$PROM" ]; then echo "FAIL: 拿不到 prometheus Service"; exit 1; fi
echo "Prometheus: $PROM"

T=$(curl -s -m 10 "http://$PROM/api/v1/targets?state=active")
total=$(printf '%s' "$T" | grep -o '"health":"' | wc -l)
up=$(printf '%s' "$T" | grep -o '"health":"up"' | wc -l)
down=$(printf '%s' "$T" | grep -o '"health":"down"' | wc -l)
echo "targets_total=$total  up=$up  down=$down"

A=$(curl -s -m 10 "http://$PROM/api/v1/alerts")
echo "alerts_firing=$(printf '%s' "$A" | grep -o '"state":"firing"' | wc -l)"

R=$(curl -s -m 10 "http://$PROM/api/v1/rules?type=alert")
echo "alert_rules=$(printf '%s' "$R" | grep -o '"type":"alerting"' | wc -l)"

GF=$(kubectl -n monitoring get svc grafana -o jsonpath='{.spec.clusterIP}:{.spec.ports[0].port}' 2>/dev/null)
echo "Grafana: $GF"
n=$(kubectl -n monitoring exec deploy/grafana -- sh -c 'ls /var/lib/grafana/dashboards 2>/dev/null | wc -l' 2>/dev/null | tr -d '\r')
echo "dashboards=$n"

if [ "$down" -eq 0 ]; then echo "结论：全部 target 在线"; else echo "结论：有 $down 个 target 掉线，用 731-target-down.sh 定位"; fi
