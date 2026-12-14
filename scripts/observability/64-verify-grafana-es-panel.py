#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""集群内验证 Grafana 三个关键数据通路是否真的出数（不是"配置看起来对"）：
  1) es-main 数据源健康
  2) 首页「日志行速率（全集群）」查询（date_histogram）
  3) 首页「日志量 Top 命名空间」查询（terms）
  4) 首页「Span 速率」查询（thanos-main + traces_calls_total）
用法: python3 - <user:pass>
"""
import base64
import json
import sys
import urllib.request

G = "http://grafana.monitoring.svc.cluster.local:3000"
A = base64.b64encode(sys.argv[1].encode()).decode()


def call(path, payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(G + path, data=data,
                                 headers={"Content-Type": "application/json",
                                          "Authorization": "Basic " + A})
    return json.load(urllib.request.urlopen(req, timeout=30))


def summarize(name, res):
    r = res["results"]["A"]
    if r.get("error"):
        print(name, "ERROR:", str(r["error"])[:200])
        return
    frames = r.get("frames", [])
    total = 0
    for f in frames:
        vals = f.get("data", {}).get("values", [])
        if len(vals) >= 2:
            total += sum(v for v in vals[1] if isinstance(v, (int, float)))
    print(name, "frames =", len(frames), "sum =", round(total, 3))


h = call("/api/datasources/uid/es-main/health")
print("ES 数据源:", h.get("status"), h.get("message", "")[:80])

ES = {"type": "elasticsearch", "uid": "es-main"}
summarize("日志行速率(date_histogram)", call("/api/ds/query", {
    "queries": [{"refId": "A", "datasource": ES, "query": "", "alias": "",
                 "timeField": "@timestamp",
                 "metrics": [{"id": "1", "type": "count"}],
                 "bucketAggs": [{"id": "2", "type": "date_histogram", "field": "@timestamp",
                                 "settings": {"interval": "auto", "min_doc_count": "0"}}]}],
    "from": "now-3h", "to": "now"}))

summarize("Top 命名空间(terms)", call("/api/ds/query", {
    "queries": [{"refId": "A", "datasource": ES, "query": "", "alias": "",
                 "timeField": "@timestamp",
                 "metrics": [{"id": "1", "type": "count"}],
                 "bucketAggs": [{"id": "3", "type": "terms", "field": "kubernetes.namespace",
                                 "settings": {"order": "desc", "orderBy": "_count", "size": "15"}}]}],
    "from": "now-3h", "to": "now"}))

TH = {"type": "prometheus", "uid": "thanos-main"}
summarize("Span 速率(thanos)", call("/api/ds/query", {
    "queries": [{"refId": "A", "datasource": TH, "expr": "sum by (service_name) (rate(traces_calls_total[5m]))",
                 "instant": False, "range": True}],
    "from": "now-1h", "to": "now"}))