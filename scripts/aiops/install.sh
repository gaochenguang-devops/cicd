#!/bin/sh
# 安装 AIOps 网关（宿主 systemd，端口 8082），前置：gateway.py 已放到 /data/aiops/gateway.py
set -e

mkdir -p /data/aiops
chmod 700 /data/aiops

if [ ! -f /data/aiops/gateway.py ]; then
  echo "缺少 /data/aiops/gateway.py（先用 ssh_exec.py --put 上传）"; exit 1
fi

cat > /data/aiops/aiops.env <<EOF
OLLAMA_URL=__AIOPS_OLLAMA_URL__
AIOPS_MODEL=__AIOPS_MODEL__
AIOPS_TOKEN=__AIOPS_TOKEN__
AIOPS_PORT=8095
AIOPS_DATA_DIR=/data/aiops
AIOPS_NUM_PREDICT=900
AIOPS_JSON_MODE=1
AIOPS_NOTIFY_URL=__AIOPS_NOTIFY_URL__
# 噪声告警是否也推送（0=不推，降噪）；模型故障时是否原样转发兜底（1=转发）
AIOPS_NOTIFY_NOISE=0
AIOPS_NOTIFY_FALLBACK=1
# 根因窗口：根因告警确认后 N 秒内，派生告警不调模型直接判噪声
AIOPS_ROOT_WINDOW_SEC=600
AIOPS_LLM_TIMEOUT=180
AIOPS_RATE_LIMIT_SEC=15
AIOPS_DEDUP_TTL_SEC=3600
AIOPS_MAX_QUEUE=12
AIOPS_MAX_TEXT=6000
EOF
chmod 600 /data/aiops/aiops.env

cat > /etc/systemd/system/aiops-gateway.service <<'UNIT'
[Unit]
Description=AIOps Gateway (Ollama alert triage & log diagnosis)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=/data/aiops/aiops.env
ExecStart=/usr/bin/python3 /data/aiops/gateway.py
Restart=always
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable aiops-gateway >/dev/null 2>&1 || true
systemctl restart aiops-gateway
sleep 3

echo "=== service ==="
systemctl is-enabled aiops-gateway; systemctl is-active aiops-gateway
echo "=== healthz ==="
curl -sS --max-time 8 "http://127.0.0.1:8095/healthz" | python3 -m json.tool 2>/dev/null || \
  curl -sS --max-time 8 "http://127.0.0.1:8095/healthz"
echo
echo "=== 最近日志 ==="
journalctl -u aiops-gateway -n 8 --no-pager | tail -8
