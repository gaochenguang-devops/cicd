#!/usr/bin/env python3
"""530-ldap-group-sync.py —— 把 LDAP 的 groupOfNames 同步成 OpenProject 用户组

为什么需要它：OpenProject 社区版把「LDAP 组同步」划到了企业版（企业版才有
Administration → LDAP group sync）。社区版只送用户级 LDAP 登录，所以组的
映射用这个脚本走 API v3 自己做，效果等价：LDAP 组 → OP 组 → OP 项目成员角色。

规则：
  cn=developers  -> OP 组 "developers"（成员=组内 uid 对应的 OP 用户）
  cn=devops      -> OP 组 "devops"
  cn=platform-admins -> OP 组 "platform-admins"
用户必须已经在 OP 里存在（首次 LDAP 登录会自动建号），不存在就跳过并打印。

用法：
  export OPENPROJECT_URL=https://openproject.corp.local
  export OPENPROJECT_TOKEN=xxxx
  export LDAP_URI=ldap://192.168.200.12:389
  export LDAP_BIND_DN='cn=admin,dc=corp,dc=local'
  export LDAP_BIND_PASS='...'
  python3 530-ldap-group-sync.py           # 应用
  DRY_RUN=1 python3 530-ldap-group-sync.py # 只看差异
"""
import base64
import json
import os
import re
import ssl
import subprocess
import sys
import urllib.request

OP_URL = os.environ.get("OPENPROJECT_URL", "https://openproject.corp.local")
TOKEN = os.environ["OPENPROJECT_TOKEN"]
LDAP_URI = os.environ.get("LDAP_URI", "ldap://192.168.200.12:389")
BIND_DN = os.environ.get("LDAP_BIND_DN", "cn=admin,dc=corp,dc=local")
BIND_PASS = os.environ["LDAP_BIND_PASS"]
BASE_DN = os.environ.get("LDAP_BASE_DN", "dc=corp,dc=local")
DRY_RUN = os.environ.get("DRY_RUN") == "1"

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE
AUTH = "Basic " + base64.b64encode(f"apikey:{TOKEN}".encode()).decode()


def api(method, path, payload=None):
    url = OP_URL.rstrip("/") + path
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", AUTH)
    if data:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, context=CTX, timeout=30) as r:
        body = r.read().decode() or "{}"
        return r.status, json.loads(body)


def ldap_groups():
    """返回 {组名: {uid,...}}"""
    out = subprocess.run(
        ["ldapsearch", "-x", "-LLL", "-H", LDAP_URI, "-D", BIND_DN, "-w", BIND_PASS,
         "-b", BASE_DN, "(objectClass=groupOfNames)", "cn", "member"],
        capture_output=True, text=True, check=True).stdout
    groups, cur = {}, None
    for line in out.splitlines():
        if line.startswith("cn: "):
            cur = line[4:].strip()
            groups.setdefault(cur, set())
        elif line.startswith("member: ") and cur:
            m = re.search(r"uid=([^,]+)", line)
            if m:
                groups[cur].add(m.group(1))
    return groups


def op_users():
    users, page = {}, 1
    while page <= 10:
        _, d = api("GET", f"/api/v3/users?pageSize=100&page={page}")
        els = d["_embedded"]["elements"]
        for u in els:
            users[u["login"]] = u["id"]
        if len(els) < 100:
            break
        page += 1
    return users


def op_groups():
    groups = {}
    _, d = api("GET", "/api/v3/groups")
    for g in d["_embedded"]["elements"]:
        groups[g["name"]] = g["id"]
    return groups


def main():
    lgroups = ldap_groups()
    users = op_users()
    ogroups = op_groups()
    print(f"LDAP 组 {len(lgroups)} 个，OP 用户 {len(users)} 个，OP 组 {len(ogroups)} 个")
    changed = 0

    for name, uids in sorted(lgroups.items()):
        members = sorted(uid for uid in uids if uid in users)
        missing = sorted(uid for uid in uids if uid not in users)

        gid = ogroups.get(name)
        if gid is None:
            if DRY_RUN:
                print(f"[dry] 新建组 {name} 成员={members}")
                continue
            _, g = api("POST", "/api/v3/groups", {"name": name})
            gid = g["id"]
            ogroups[name] = gid
            print(f"新建组 {name} (id={gid})")
            changed += 1

        payload = {"_links": {"members": [{"href": f"/api/v3/users/{users[u]}"} for u in members]}}
        if DRY_RUN:
            print(f"[dry] 同步组 {name}: 成员={members} 未建号={missing}")
            continue
        status, _ = api("PATCH", f"/api/v3/groups/{gid}", payload)
        print(f"同步组 {name}: 成员={members} 未建号={missing} (HTTP {status})")
        changed += 1

    print(f"完成，变更 {changed} 个组")


if __name__ == "__main__":
    sys.exit(main())
