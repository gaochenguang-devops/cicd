#!/usr/bin/env python3
"""同步 ci/mr-summary.py 的改动到 MR 分支"""
import json
import urllib.request

API = "http://192.168.200.12/api/v4"
TOKEN = "__GITLAB_PAT__"

with open("/root/mr-ci/mr-summary.py", encoding="utf-8") as f:
    content = f.read()

payload = {
    "branch": "feature/mr-gate",
    "commit_message": "ci: 汇总评论不再把自己写成 running，阶段按真实顺序排列",
    "actions": [{"action": "update", "file_path": "ci/mr-summary.py", "content": content}],
}
req = urllib.request.Request(f"{API}/projects/4/repository/commits",
                             data=json.dumps(payload).encode(), method="POST",
                             headers={"PRIVATE-TOKEN": TOKEN, "Content-Type": "application/json"})
try:
    with urllib.request.urlopen(req, timeout=60) as r:
        print("commit:", json.loads(r.read()).get("short_id"))
except urllib.error.HTTPError as e:
    print("HTTP", e.code, e.read().decode()[:300])