#!/usr/bin/env bash
set -uo pipefail
TOK=__GITLAB_PAT__
G=http://192.168.200.12/api/v4
echo "=== demo-maven webhooks ==="
curl -s -H "PRIVATE-TOKEN: $TOK" "$G/projects/root%2Fdemo-maven/hooks" | python3 -c 'import sys,json;[print(h["id"],h["url"],"tag_push=",h.get("tag_push_events"),"push=",h.get("push_events")) for h in json.load(sys.stdin)]'
echo
ID=$(curl -s -H "PRIVATE-TOKEN: $TOK" "$G/projects/root%2Fdemo-maven/hooks" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["id"] if d else "")')
echo "=== webhook $ID 最近 5 次投递 ==="
curl -s -H "PRIVATE-TOKEN: $TOK" "$G/projects/root%2Fdemo-maven/hooks/$ID/events" | python3 -c '
import sys,json
d=json.load(sys.stdin)[:5]
for e in d:
    print("", e.get("created_at"), e.get("event_type"), "->", e.get("response_status"), (e.get("request_data") or {}).get("ref",""))
'