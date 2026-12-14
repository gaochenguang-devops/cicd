#!/usr/bin/env python3
"""把 MR 门禁流水线的结果汇总成一条 MR 评论。

设计要点：
1. 用固定 marker 识别自己发的那条评论，重复跑只更新不刷屏；
2. 结论（✅/❌）放第一行，评审人不用点开链接就能判断能不能合；
3. 每个阶段附「失败时该看什么」，避免评审人只看到一个红点。
"""
import json
import os
import urllib.error
import urllib.request

API = os.environ["CI_API_V4_URL"]
PROJECT = os.environ["CI_PROJECT_ID"]
MR_IID = os.environ.get("CI_MERGE_REQUEST_IID")
TOKEN = os.environ["GITLAB_API_TOKEN"]
PIPELINE = os.environ["CI_PIPELINE_ID"]
MARKER = "<!-- mr-gate-summary -->"

SONAR_ID = os.environ.get("SONAR_PROJECT_KEY", "com.corp:maven-demo").replace(":", "%3A")
SONAR_URL = f"https://sonar.corp.local/dashboard?id={SONAR_ID}"
PIPE_URL = f"{os.environ['CI_PROJECT_URL']}/-/pipelines/{PIPELINE}"


def api(path, method="GET", payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(
        API + path,
        data=data,
        method=method,
        headers={"PRIVATE-TOKEN": TOKEN, "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        body = resp.read()
        return json.loads(body) if body else {}


ICON = {"success": "✅", "failed": "❌", "canceled": "🚫", "skipped": "⏭️",
        "running": "🔄", "pending": "⏳", "manual": "✋"}
STAGE_CN = {"check": "① 代码检查", "test": "② 单元测试", "scan": "③ Sonar 扫描",
            "notify": "④ 汇总"}
HINT = {
    "code-check": "编译或依赖解析失败，看 job 日志里第一个 `[ERROR]` 行",
    "unit-test": "有单测没通过，MR 的 Tests 页签能看到具体用例和堆栈",
    "sonar-scan": "质量门禁未通过，点 Sonar 链接看 New Code 的覆盖率/重复率/异味",
}

jobs = api(f"/projects/{PROJECT}/pipelines/{PIPELINE}/jobs?per_page=100")
SELF = os.environ.get("CI_JOB_NAME", "mr-summary")   # 汇总 job 自己还在跑，不能把它写成 🔄
ORDER = ["check", "test", "scan", "notify"]
rows = []
failed = []
for j in sorted(jobs, key=lambda x: (ORDER.index(x["stage"]) if x["stage"] in ORDER else 99, x["name"])):
    if j["name"] == SELF:
        continue
    icon = ICON.get(j["status"], "❔")
    dur = j.get("duration") or 0
    rows.append(f"| {STAGE_CN.get(j['stage'], j['stage'])} | {j['name']} | {icon} {j['status']} | {dur:.0f}s |")
    if j["status"] == "failed":
        failed.append(j["name"])

cov = os.environ.get("COVERAGE", "n/a")
verdict = "✅ 全部门禁通过，可以评审合并" if not failed else f"❌ {len(failed)} 项未通过，先修再合"

body = f"""{MARKER}
### 合并请求门禁：{verdict}

| 阶段 | Job | 结果 | 耗时 |
|---|---|---|---|
{chr(10).join(rows)}

- 行覆盖率：**{cov}%**
- 代码扫描：[SonarQube `{os.environ.get('SONAR_PROJECT_KEY', 'com.corp:maven-demo')}`]({SONAR_URL})
- 流水线详情：[pipeline #{PIPELINE}]({PIPE_URL})
- 提交：`{os.environ.get('CI_COMMIT_SHORT_SHA', '')}` · 分支：`{os.environ.get('CI_MERGE_REQUEST_SOURCE_BRANCH_NAME', '')}`
"""
if failed:
    body += "\n**失败排查**\n" + "\n".join(f"- `{n}`：{HINT.get(n, '看 job 日志')}" for n in failed)

if not MR_IID:
    print("非 MR 流水线，跳过评论")
    raise SystemExit(0)

notes = api(f"/projects/{PROJECT}/merge_requests/{MR_IID}/notes?per_page=100")
mine = next((n for n in notes if MARKER in (n.get("body") or "")), None)
if mine:
    api(f"/projects/{PROJECT}/merge_requests/{MR_IID}/notes/{mine['id']}", "PUT", {"body": body})
    print(f"已更新评论 note={mine['id']}")
else:
    created = api(f"/projects/{PROJECT}/merge_requests/{MR_IID}/notes", "POST", {"body": body})
    print(f"已新建评论 note={created.get('id')}")