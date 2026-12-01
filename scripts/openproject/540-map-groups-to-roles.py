#!/usr/bin/env python3
"""540-map-groups-to-roles.py —— LDAP 组 -> OpenProject 项目成员角色

背景：OpenProject 社区版没有「LDAP 组同步」（企业版功能），所以组和角色的
映射拆成两件可 review 的事：
  1) 530-ldap-group-sync.py    LDAP 用户  -> OP 组成员
  2) 本脚本                      LDAP 组名  -> OP 项目成员角色
两者合起来等价于企业版的 LDAP group sync：LDAP 里加人 -> 组里加人 -> 项目权限自动生效。

做法：把「OP 组」本身加成项目成员（principal = group），而不是逐个用户加成员。
这样 530 每次同步组成员后，项目权限自动跟着变，不需要再跑一次本脚本。

映射表：同目录 ldap-group-roles.json，roles 用规范键 project_admin / member / reader
（OP 的角色名是本地化的，脚本按中英文别名 + id 兜底解析，换语言界面也不会挂）。

用法：
  export OPENPROJECT_URL=https://openproject.corp.local
  export OPENPROJECT_TOKEN=xxxx
  python3 540-map-groups-to-roles.py                 # 应用
  DRY_RUN=1 python3 540-map-groups-to-roles.py       # 只看差异
  MAPPING=/path/other.json python3 540-map-groups-to-roles.py
"""
import base64
import json
import os
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
OP_URL = os.environ.get("OPENPROJECT_URL", "https://openproject.corp.local")
TOKEN = os.environ["OPENPROJECT_TOKEN"]
MAPPING = os.environ.get("MAPPING", os.path.join(HERE, "ldap-group-roles.json"))
DRY_RUN = os.environ.get("DRY_RUN") == "1"

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE
AUTH = "Basic " + base64.b64encode(f"apikey:{TOKEN}".encode()).decode()

# 角色别名：OP 15 中文界面下 name 是「项目管理员/成员/阅读者」
ROLE_ALIASES = {
    "project_admin": (11, ["项目管理员", "Project admin", "Project administrator"]),
    "member": (9, ["成员", "Member"]),
    "reader": (10, ["阅读者", "Reader"]),
}


def api(method, path, payload=None):
    url = OP_URL.rstrip("/") + path
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", AUTH)
    req.add_header("Accept", "application/json")
    if data:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, context=CTX, timeout=30) as r:
            body = r.read().decode() or "{}"
            return r.status, json.loads(body)
    except urllib.error.HTTPError as e:
        print(f"[HTTP {e.code}] {method} {path}\n{e.read().decode()[:600]}")
        raise


def collect(path):
    out, page = [], 1
    while page <= 20:
        sep = "&" if "?" in path else "?"
        _, d = api("GET", f"{path}{sep}pageSize=100&page={page}")
        els = d["_embedded"]["elements"]
        out += els
        if len(els) < 100:
            break
        page += 1
    return out


def main():
    with open(MAPPING, encoding="utf-8") as f:
        cfg = json.load(f)

    projects = {p["identifier"]: p for p in collect("/api/v3/projects")}
    groups = {g["name"]: g for g in collect("/api/v3/groups")}
    roles = collect("/api/v3/roles")

    proj = projects.get(cfg["project"])
    if not proj:
        sys.exit(f"项目 {cfg['project']} 不存在，现有：{sorted(projects)}")
    pid = proj["id"]

    def role_of(key):
        want_id, names = ROLE_ALIASES[key]
        for r in roles:
            if r["name"] in names:
                return r
        for r in roles:
            if r["id"] == want_id:
                return r
        sys.exit(f"角色 {key} 解析失败，现有角色：{[(r['id'], r['name']) for r in roles]}")

    flt = json.dumps([{"project": {"operator": "=", "values": [str(pid)]}}])
    memberships = collect("/api/v3/memberships?filters=" + urllib.parse.quote(flt))
    by_principal = {m["_links"]["principal"]["href"]: m for m in memberships}

    print(f"项目 {cfg['project']}(id={pid}) 现有成员 {len(memberships)} 个；映射 {len(cfg['bindings'])} 条")
    created = updated = skipped = 0

    for b in cfg["bindings"]:
        gname = b["ldap_group"]
        g = groups.get(gname)
        if not g:
            print(f"跳过 {gname}：OP 里没有同名组（先跑 530-ldap-group-sync.py）")
            skipped += 1
            continue
        href = g["_links"]["self"]["href"]
        wanted = [role_of(k) for k in b["roles"]]

        cur = by_principal.get(href)
        if cur:
            cur_roles = sorted(r["href"] for r in cur["_links"]["roles"])
            want_roles = sorted(f"/api/v3/roles/{r['id']}" for r in wanted)
            if cur_roles == want_roles:
                print(f"= {gname}: 已是 {[r['name'] for r in wanted]}，跳过")
                continue
            if DRY_RUN:
                print(f"[dry] 改 {gname}: 角色 {cur_roles} -> {want_roles}")
                continue
            api("PATCH", f"/api/v3/memberships/{cur['id']}",
                {"_links": {"roles": [{"href": h} for h in want_roles]}})
            print(f"~ {gname}: 角色更新为 {[r['name'] for r in wanted]}")
            updated += 1
        else:
            if DRY_RUN:
                print(f"[dry] 新增 {gname} 为项目成员，角色 {[r['name'] for r in wanted]}")
                continue
            api("POST", "/api/v3/memberships", {
                "_links": {
                    "principal": {"href": href},
                    "roles": [{"href": f"/api/v3/roles/{r['id']}"} for r in wanted],
                    "project": {"href": f"/api/v3/projects/{pid}"},
                }
            })
            print(f"+ {gname} 加入项目，角色 {[r['name'] for r in wanted]}")
            created += 1

    print(f"完成：新增 {created}，更新 {updated}，跳过 {skipped}")


if __name__ == "__main__":
    sys.exit(main())
