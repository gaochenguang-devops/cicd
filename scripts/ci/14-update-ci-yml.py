#!/usr/bin/env python3
"""更新已提交的 .gitlab-ci.yml（fix sonar 插件坐标）"""
import json
import urllib.request

API = "http://192.168.200.12/api/v4"
TOKEN = "__GITLAB_PAT__"
PROJ = 4
BRANCH = "feature/mr-gate"

with open("/root/mr-ci/gitlab-ci.yml", encoding="utf-8") as f:
    content = f.read()

payload = {
    "branch": BRANCH,
    "commit_message": "ci: sonar 用完整插件坐标调用（Nexus 无 plugin 前缀元数据）",
    "actions": [{"action": "update", "file_path": ".gitlab-ci.yml", "content": content}],
}
req = urllib.request.Request(
    f"{API}/projects/{PROJ}/repository/commits",
    data=json.dumps(payload).encode(), method="POST",
    headers={"PRIVATE-TOKEN": TOKEN, "Content-Type": "application/json"})
try:
    with urllib.request.urlopen(req, timeout=60) as r:
        print("commit:", json.loads(r.read()).get("short_id"))
except urllib.error.HTTPError as e:
    print("HTTP", e.code, e.read().decode()[:400])