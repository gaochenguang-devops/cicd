#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""向 OTel Collector 发一对 client/server span，验证 servicegraph connector 能成边。"""
import json
import time
import urllib.request

URL = 'http://otel-collector.monitoring.svc.cluster.local:4318/v1/traces'


def ra(service, spans):
    return {'resource': {'attributes': [{'key': 'service.name', 'value': {'stringValue': service}}]},
            'scopeSpans': [{'scope': {'name': 'smoke'}, 'spans': spans}]}


def span(sid, name, kind, start, end, parent=None):
    s = {'traceId': 'a' * 24 + f'{int(time.time()) % 10**8:08d}', 'spanId': sid, 'name': name,
         'kind': kind, 'startTimeUnixNano': str(start), 'endTimeUnixNano': str(end)}
    if parent:
        s['parentSpanId'] = parent
    return s


now = int(time.time() * 1e9)
for i in range(6):
    tid = f'{i:02d}' + 'b' * 30
    c_sid, s_sid = f'{i:02d}' + '1' * 14, f'{i:02d}' + '2' * 14
    c = span(c_sid, 'GET /api/order', 3, now + i * 10**9, now + i * 10**9 + 30 * 10**6)
    c['traceId'] = tid
    s = span(s_sid, 'POST /order', 2, now + i * 10**9 + 2 * 10**6, now + i * 10**9 + 28 * 10**6, parent=c_sid)
    s['traceId'] = tid
    body = {'resourceSpans': [ra('api-gateway', [c]), ra('order-service', [s])]}
    req = urllib.request.Request(URL, data=json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json'})
    print(i, urllib.request.urlopen(req, timeout=10).status)
print('sent 6 trace pairs')