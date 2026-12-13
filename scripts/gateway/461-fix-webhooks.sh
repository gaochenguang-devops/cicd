#!/usr/bin/env bash
set -uo pipefail
TOK=__GITLAB_PAT__
G=http://192.168.200.12/api/v4
H="PRIVATE-TOKEN: $TOK"

fix(){ # $1=project $2=hook $3=new url
  echo "-- 修 project=$1 hook=$2 -> $3"
  curl -s -X PUT -H "$H" "$G/projects/$1/hooks/$2" --data-urlencode "url=$3" \
    | python3 -c 'import sys,json;d=json.load(sys.stdin);print("   现在:",d.get("url"),"| tag_push=",d.get("tag_push_events"),"| 有token=",bool(d.get("token")))'
}

fix 4 3 "https://jenkins.corp.local/project/maven-demo-pipeline"
fix 2 2 "https://argocd.corp.local/api/webhook"
fix 1 1 "https://argocd.corp.local/api/webhook"

echo
echo "=== 清掉 /etc/hosts 里 podinfo/webapp 两条死域名 ==="
cp -a /etc/hosts /etc/hosts.bak.$(date +%H%M%S)
sed -i 's/ podinfo\.corp\.local//g; s/ webapp\.corp\.local//g' /etc/hosts
grep -c "podinfo\|webapp" /etc/hosts || echo "  已无残留"
grep "jenkins.corp.local" /etc/hosts | head -2