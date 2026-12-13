#!/usr/bin/env python3
"""负向验证：往 MR 分支推一个编译不过的文件，看 MR 是否被门禁挡住"""
import json
import sys
import urllib.request

API = "http://192.168.200.12/api/v4"
TOKEN = "__GITLAB_PAT__"
PROJ = 4
BRANCH = "feature/mr-gate"
BROKEN = "src/main/java/com/corp/demo/BrokenDemo.java"

SAMPLE = """package com.corp.demo;

public class BrokenDemo {
    public static void main(String[] args) {
        this is not java;  // 故意写错，验证门禁能否拦住
    }
}
"""


def api(path, method="GET", payload=None):
    data = json.dumps(payload).encode() if payload else None
    req = urllib.request.Request(API + path, data=data, method=method,
                                 headers={"PRIVATE-TOKEN": TOKEN,
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        print("HTTP", e.code, e.read().decode()[:300])
        raise


if sys.argv[1] == "break":
    res = api(f"/projects/{PROJ}/repository/commits", "POST", {
        "branch": BRANCH,
        "commit_message": "test(mr-gate): 故意写坏一个类，验证门禁拦截（随后会撤回）",
        "actions": [{"action": "create", "file_path": BROKEN, "content": SAMPLE}],
    })
else:
    res = api(f"/projects/{PROJ}/repository/commits", "POST", {
        "branch": BRANCH,
        "commit_message": 'Revert "test(mr-gate): 故意写坏一个类，验证门禁拦截"\n\n负向验证通过，撤回坏代码',
        "actions": [{"action": "delete", "file_path": BROKEN}],
    })
print("commit:", res.get("short_id"), res.get("title"))