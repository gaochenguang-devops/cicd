#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""诊断 Grafana ES 面板查询返回 0 帧的原因：分别试 date_histogram / terms / 组合。"""
import base64
import json
import sys
import urllib.request

G = "http://grafana.monitoring.svc.cluster.local:3000"
auth = base64.b64encode(sys.argv[1].encode()).decode()
DS = {"type": "elasticsearch", "uid": "es-main"}


def run(name, bucket_aggs, metrics=None):
    q = {
        "queries": [{
            "refId": "A", "datasource": DS, "query": "", "alias": "",
            "timeField": "@timestamp",
            "metrics": metrics or [{"id": "1", "type": "count"}],
            "bucketAggs": bucket_aggs,
        }],
        "from": "now-3h", "to": "now",
    }
    req = urllib.request.Request(
        G + "/api/ds/query", data=json.dumps(q).encode(),
        headers={"Content-Type": "application/json", "Authorization": "Basic " + auth})
    r = json.load(urllib.request.urlopen(req, timeout=30))["results"]["A"]
    if r.get("error"):
        print(name, "ERROR", str(r["error"])[:200])
        return
    frames = r.get("frames", [])
    total = 0
    for f in frames:
        vals = f.get("data", {}).get("values", [])
        if len(vals) >= 2:
            total += sum(v for v in vals[1] if isinstance(v, (int, float)))
    print(name, "frames=", len(frames), "sum=", int(total))


run("A date_histogram only", [
    {"id": "2", "type": "date_histogram", "field": "@timestamp",
     "settings": {"interval": "auto", "min_doc_count": "0"}}])

run("B terms only (table)", [
    {"id": "3", "type": "terms", "field": "kubernetes.namespace",
     "settings": {"order": "desc", "orderBy": "_count", "size": "10"}}])

run("C histogram + terms", [
    {"id": "2", "type": "date_histogram", "field": "@timestamp",
     "settings": {"interval": "auto", "min_doc_count": "0"}},
    {"id": "3", "type": "terms", "field": "kubernetes.namespace",
     "settings": {"order": "desc", "orderBy": "_count", "size": "10"}}])

run("D histogram + range", [
    {"id": "2", "type": "date_histogram", "field": "@timestamp",
     "settings": {"interval": "auto", "min_doc_count": "0"}},
    {"id": "4", "type": "terms", "field": "kubernetes.namespace",
     "settings": {"size": "10"}}],
    metrics=[{"id": "1", "type": "count", "field": "count"}])


def raw(body):
    req = urllib.request.Request(
        G + "/api/datasources/proxy/uid/es-main/" + body, method="GET",
        headers={"Authorization": "Basic " + auth})
    return urllib.request.urlopen(req, timeout=30).read()[:200]


print("ES _count all:", raw("k8s-logs-*/_count"))
print("ES _count 3h:", raw("k8s-logs-*/_count?q=@timestamp:%5Bnow-3h%20TO%20now%5D"))