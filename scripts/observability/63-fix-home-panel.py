#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 home-overview 的日志面板从 Loki 目标改写成 Elasticsearch 目标（幂等）。

实测结论（2026-12-13，Grafana 11.3 + es-main）：
  纯 date_histogram           → frames=1 可用
  纯 terms（表格）            → frames=1 可用
  date_histogram + terms 组合 → frames=0（ES 插件不支持这种两级桶）
所以拆成两个面板：
  22 「日志行速率（全集群）」  timeseries + date_histogram
  23 「日志量 Top 命名空间」   table    + terms
"""
import json

P = 'manifests/monitoring/dashboards/home-overview.json'
DS = {'type': 'elasticsearch', 'uid': '${logs_ds}'}

d = json.load(open(P, encoding='utf-8'))


def walk(ps):
    for i, x in enumerate(ps):
        if x.get('type') == 'row' and x.get('panels'):
            walk(x['panels'])
        if x.get('id') == 22:
            custom = x.get('fieldConfig', {}).get('defaults', {}).get('custom', {})
            ps[i] = {
                'id': 22,
                'type': 'timeseries',
                'title': '日志行速率（全集群）',
                'datasource': dict(DS),
                'gridPos': dict(x['gridPos'], w=12),
                'targets': [{
                    'refId': 'A',
                    'datasource': dict(DS),
                    'query': '',
                    'alias': '日志行/秒',
                    'timeField': '@timestamp',
                    'metrics': [{'id': '1', 'type': 'count'}],
                    'bucketAggs': [{'id': '2', 'type': 'date_histogram', 'field': '@timestamp',
                                    'settings': {'interval': 'auto', 'min_doc_count': '0'}}],
                }],
                'fieldConfig': {
                    'defaults': {
                        'unit': 'short',
                        'min': 0,
                        'description': '数据来自 Elasticsearch 索引 k8s-logs-*（全集群日志总量）。突增通常意味着某服务在刷错误日志，去右表看是哪个命名空间。',
                        'custom': custom,
                    },
                    'overrides': [],
                },
                'options': x['options'],
            }
            # 在右侧补一个 Top 命名空间表格
            table = {
                'id': 23,
                'type': 'table',
                'title': '日志量 Top 命名空间',
                'datasource': dict(DS),
                'gridPos': {'h': 8, 'w': 12, 'x': 12, 'y': x['gridPos']['y']},
                'targets': [{
                    'refId': 'A',
                    'datasource': dict(DS),
                    'query': '',
                    'alias': '',
                    'timeField': '@timestamp',
                    'metrics': [{'id': '1', 'type': 'count'}],
                    'bucketAggs': [{'id': '3', 'type': 'terms', 'field': 'kubernetes.namespace',
                                    'settings': {'order': 'desc', 'orderBy': '_count',
                                                 'size': '15', 'min_doc_count': '1'}}],
                }],
                'fieldConfig': {
                    'defaults': {'unit': 'short', 'custom': {'align': 'auto', 'cellOptions': {'type': 'auto'}}},
                    'overrides': [],
                },
                'options': {'showHeader': True, 'sortBy': [{'displayName': 'Count', 'desc': True}]},
            }
            panels = ps
            if not any(getattr(p, 'get', lambda k, d=None: None)('id') == 23 for p in panels):
                panels.insert(i + 1, table)
            print('panel 22 -> 全集群日志速率, panel 23 -> Top 命名空间')
        if x.get('panels'):
            walk(x['panels'])


walk(d['panels'])
json.dump(d, open(P, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
print('done')