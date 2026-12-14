#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""OTLP/HTTP 冒烟测试：往 OTel Collector 发一条 span，验证 采集→Jaeger 全链路。

用法（在 192.168.200.12 上）：
    python3 61-otel-smoke-test.py                 # 默认 http://127.0.0.1:4318
    python3 61-otel-smoke-test.py http://host:4318

发的是 OTLP/HTTP 的 protobuf-JSON 编码（OTLP 规范允许 JSON），不需要装任何 SDK。
"""
import json
import os
import sys
import time
import urllib.request

endpoint = (sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:4318").rstrip("/")
trace_id = os.urandom(16).hex()
span_id = os.urandom(8).hex()
now = int(time.time() * 1e9)

payload = {
    "resourceSpans": [{
        "resource": {"attributes": [
            {"key": "service.name", "value": {"stringValue": "otel-smoke-test"}},
            {"key": "deployment.environment", "value": {"stringValue": "corp-single-node"}},
        ]},
        "scopeSpans": [{
            "scope": {"name": "smoke", "version": "1.0.0"},
            "spans": [{
                "traceId": trace_id,
                "spanId": span_id,
                "name": "smoke-test-span",
                "kind": 1,
                "startTimeUnixNano": str(now - 50_000_000),
                "endTimeUnixNano": str(now),
                "attributes": [
                    {"key": "check", "value": {"stringValue": "pipeline"}},
                ],
                "status": {"code": 1},
            }],
        }],
    }]
}

req = urllib.request.Request(
    endpoint + "/v1/traces",
    data=json.dumps(payload).encode(),
    headers={"Content-Type": "application/json"},
    method="POST",
)
with urllib.request.urlopen(req, timeout=10) as r:
    body = r.read().decode() or "(empty body = 成功)"
print("POST %s/v1/traces -> %s %s" % (endpoint, r.status, body))
print("trace_id=%s" % trace_id)