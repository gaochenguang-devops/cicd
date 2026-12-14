#!/bin/bash
# 手册配套实测：验证 keyword vs text 的查询差异，并给 app.* 加 keyword 子字段的动态模板
set -u
ES=http://127.0.0.1:30200

echo "################ 实测 A：text 与 keyword 的查询差异 ################"
SRC="prod-app/maven-demo-7955445dbd-gz8gm"
echo "-- A1 term 查 k8s_src（text 类型，期望 0 条）"
curl -s -X POST "$ES/k8s-logs-*/_count" -H 'Content-Type: application/json' \
  -d "{\"query\":{\"term\":{\"k8s_src\":\"$SRC\"}}}"; echo
echo "-- A2 match_phrase 查 k8s_src（text 类型，期望有结果）"
curl -s -X POST "$ES/k8s-logs-*/_count" -H 'Content-Type: application/json' \
  -d "{\"query\":{\"match_phrase\":{\"k8s_src\":\"$SRC\"}}}"; echo
echo "-- A3 term 查 kubernetes.namespace（keyword 类型，期望有结果）"
curl -s -X POST "$ES/k8s-logs-*/_count" -H 'Content-Type: application/json' \
  -d '{"query":{"term":{"kubernetes.namespace":"prod-app"}}}'; echo
echo "-- A4 wildcard 查 container.image.name（text，可用）"
curl -s -X POST "$ES/k8s-logs-*/_count" -H 'Content-Type: application/json' \
  -d '{"query":{"match":{"container.image.name":"*1.0.9-c18fa270bb5e*"}}}'; echo

echo ""
echo "################ 实测 B：给 app.* 补 .keyword 子字段（动态模板） ################"
python3 - <<'PY'
import json,urllib.request
ES="http://127.0.0.1:30200"
tpl=json.load(urllib.request.urlopen(ES+"/_index_template/k8s-logs"))
t=tpl["index_templates"][0]["index_template"]
t.setdefault("template",{}).setdefault("mappings",{}).setdefault("dynamic_templates",[])
t["template"]["mappings"]["dynamic_templates"]=[{
  "app_strings_as_keyword":{
    "path_match":"app.*",
    "mapping":{"type":"text","fields":{"keyword":{"type":"keyword","ignore_above":512}}}
  }
}]
req=urllib.request.Request(ES+"/_index_template/k8s-logs",data=json.dumps(t).encode(),
    headers={"Content-Type":"application/json"},method="PUT")
print("PUT template ->", urllib.request.urlopen(req).read().decode()[:80])
PY

echo "-- 新建测试索引，写入一条带 app.custom_field 的文档"
curl -s -X DELETE "$ES/k8s-logs-tpltest" >/dev/null 2>&1
curl -s -X PUT "$ES/k8s-logs-tpltest" >/dev/null
curl -s -X PUT "$ES/k8s-logs-tpltest/_doc/1" -H 'Content-Type: application/json' \
  -d '{"@timestamp":"2026-12-11T15:00:00Z","message":"hello","app":{"custom_field":"abc","level":"ERROR"}}' >/dev/null
sleep 2
curl -s "$ES/k8s-logs-tpltest/_mapping" | python3 -c "
import sys,json
d=json.load(sys.stdin)
p=d['k8s-logs-tpltest']['mappings']['properties']['app']['properties']
for k,v in p.items():
    subs=list(v.get('fields',{}).keys())
    print(f'  app.{k}: type={v.get(\"type\")} sub={subs}')
"
echo "  -> 有 keyword 子字段即说明动态模板生效（新字段才生效，历史索引不变）"
curl -s -X DELETE "$ES/k8s-logs-tpltest" >/dev/null; echo "测试索引已删除"