#!/bin/bash
# 修 Filebeat 元数据缺失：换用 logs_path 匹配器 + 只采最近 1 小时，清理后重建
set -u
ES=http://127.0.0.1:30200

echo "=== 1. apply 新 filebeat 配置 ==="
kubectl apply -f /root/elk/40-filebeat.yaml
kubectl -n elk rollout status ds/filebeat --timeout=120

echo "=== 2. 删除缺元数据的旧索引 ==="
curl -s -X DELETE "$ES/k8s-logs-*" | head -c 200; echo

echo "=== 3. 清空 Filebeat 采集进度（让它按新规则重头读） ==="
kubectl -n elk delete pod -l app=filebeat --wait=true --timeout=60s
sleep 3
rm -rf /var/lib/filebeat-data/registry && mkdir -p /var/lib/filebeat-data/registry
rm -rf /var/lib/filebeat-data/diskqueue
echo "cleared"

echo "=== 4. 等 Filebeat 重新起来并采集 ==="
kubectl -n elk rollout status ds/filebeat --timeout=120
sleep 25
kubectl -n elk get pods -l app=filebeat

echo ""
echo "=== 5. 验证 kubernetes.* 元数据是否已补齐 ==="
sleep 15
curl -s -X POST "$ES/k8s-logs-*/_search" -H 'Content-Type: application/json' -d '{
  "size": 1, "sort": [{"@timestamp": "desc"}],
  "_source": ["@timestamp","message","kubernetes.namespace","kubernetes.pod.name","kubernetes.container.name","kubernetes.node.name"]
}' | python3 -m json.tool 2>/dev/null | head -40