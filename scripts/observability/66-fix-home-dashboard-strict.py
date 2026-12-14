#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""home-overview 修复（幂等）：
1) 清掉误插的重复面板（日志量 Top 命名空间 / id 冲突）；
2) 用全局唯一 id 重新插入 Top 命名空间表格；
3) 打印所有面板的数据源类型，揪出仍指向 tempo 的残留。
"""
import json

P = 'manifests/monitoring/dashboards/home-overview.json'
DS = {'type': 'elasticsearch', 'uid': '${logs_ds}'}
TITLE = '日志量 Top 命名空间'

d = json.load(open(P, encoding='utf-8'))


def flatten(ps, out):
    for p in ps:
        out.append(p)
        if p.get('panels'):
            flatten(p['panels'], out)


# 1) 删掉所有同名/重复 id 的面板
allp = []
flatten(d['panels'], allp)
ids = [p.get('id') for p in allp]
dups = {i for i in ids if ids.count(i) > 1}


def prune(ps):
    for i in range(len(ps) - 1, -1, -1):
        p = ps[i]
        if p.get('panels'):
            prune(p['panels'])
        if p.get('title') == TITLE:
            del ps[i]


prune(d['panels'])

allp = []
flatten(d['panels'], allp)
ids = [p.get('id') for p in allp]
newid = max(ids) + 1

# 2) 定位 panel 22 所在列表，插入新表格
target = None


def find_list(ps):
    global target
    for i, p in enumerate(ps):
        if p.get('id') == 22:
            target = (ps, i)
        if p.get('panels'):
            find_list(p['panels'])


find_list(d['panels'])
ps, i = target
row_y = ps[i]['gridPos']['y']
ps.insert(i + 1, {
    'id': newid,
    'type': 'table',
    'title': TITLE,
    'datasource': dict(DS),
    'gridPos': {'h': 8, 'w': 12, 'x': 12, 'y': row_y},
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
    'fieldConfig': {'defaults': {'unit': 'short',
                                 'custom': {'align': 'auto', 'cellOptions': {'type': 'auto'}}},
                    'overrides': []},
    'options': {'showHeader': True, 'footer': {'show': False}},
})

json.dump(d, open(P, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)

# 3) 报告
allp = []
flatten(d['panels'], allp)
ids = [p.get('id') for p in allp]
dups2 = sorted({i for i in ids if ids.count(i) > 1})
print('panels=', len(allp), 'dup_ids=', dups2, 'new_id=', newid)
for p in allp:
    ds = p.get('datasource') or {}
    tds = {(t.get('datasource') or {}).get('type') for t in (p.get('targets') or [])}
    print(f"  {p.get('id'):>3} {p.get('type'):<12} {ds.get('type','-'):<14} {p.get('title')}  targets={sorted(t for t in tds if t)}")