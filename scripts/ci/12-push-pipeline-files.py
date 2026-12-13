#!/usr/bin/env python3
"""把 MR 门禁流水线文件提交到 demo-maven 的新分支"""
import json
import urllib.request

API = "http://192.168.200.12/api/v4"
TOKEN = "__GITLAB_PAT__"
PROJ = 4
BRANCH = "feature/mr-gate"


def api(path, method="GET", payload=None):
    data = json.dumps(payload).encode() if payload else None
    req = urllib.request.Request(API + path, data=data, method=method,
                                 headers={"PRIVATE-TOKEN": TOKEN,
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        print("HTTP", e.code, e.read().decode()[:400])
        raise


def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


payload = {
    "branch": BRANCH,
    "start_branch": "main",
    "commit_message": "ci: 新增 MR 门禁流水线（编译/单测/Sonar）+ 结果回写 MR\n\n"
                      "- code-check：编译与依赖解析\n"
                      "- unit-test：surefire 报告给 Tests 页签，JaCoCo 出覆盖率\n"
                      "- sonar-scan：qualitygate.wait=true，门禁不过即失败\n"
                      "- mr-summary：把结论汇总成一条 MR 评论（重复跑更新同一条）",
    "actions": [
        {"action": "create", "file_path": ".gitlab-ci.yml", "content": read("/root/mr-ci/gitlab-ci.yml")},
        {"action": "create", "file_path": "ci/mr-summary.py", "content": read("/root/mr-ci/mr-summary.py")},
        {"action": "update", "file_path": "pom.xml", "content": read("/root/mr-ci/pom.xml")},
    ],
}
res = api(f"/projects/{PROJ}/repository/commits", "POST", payload)
print("commit:", res.get("short_id"), res.get("title"))