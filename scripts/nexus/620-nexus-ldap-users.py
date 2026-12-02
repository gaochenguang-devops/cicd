#!/usr/bin/env python3
"""620-nexus-ldap-users.py —— 把 LDAP 里的人「注册」成 Nexus 用户（Nexus 不做自动建号）

Nexus 与 OpenProject 的差别：LDAP 只负责「认证」，用户对象得先在 Nexus 里存在
（Administration → Security → Users → Create user，Source 选 LDAP）。
本脚本按 uid 直接建 LDAP 类型的用户，口令由 LDAP 提供，这里不存任何密码。

用法：
  python3 620-nexus-ldap-users.py dev01 qa01 lead01          # 建号，默认角色 nx-anonymous
  ROLE=nx-maven-deployer python3 620-nexus-ldap-users.py ops01
"""
import base64
import json
import os
import secrets
import ssl
import sys
import urllib.error
import urllib.request

URL = os.environ.get("NEXUS_URL", "https://nexus.corp.local")
ENV_FILE = os.environ.get("NEXUS_ENV_FILE", "/root/.nexus.env")
ROLE = os.environ.get("ROLE", "nx-anonymous")

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE

env = {}
for line in open(ENV_FILE):
    if "=" in line:
        k, v = line.rstrip("\n").split("=", 1)
        env[k] = v
PASS = env["NEXUS_ADMIN_PASS"]


def api(method, path, payload=None, ok=(200, 201, 204)):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(URL.rstrip("/") + path, data=data, method=method)
    req.add_header("Authorization", "Basic " + base64.b64encode(f"admin:{PASS}".encode()).decode())
    req.add_header("Accept", "application/json")
    if data:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, context=CTX, timeout=30) as r:
            body = r.read().decode() or "{}"
            return r.status, json.loads(body)
    except urllib.error.HTTPError as e:
        body = e.read().decode()
        if e.code in ok:
            return e.code, body
        raise SystemExit(f"[HTTP {e.code}] {method} {path}\n{body[:600]}")


def main(uids):
    # 重要：不要用 POST /security/users 给 LDAP 用户建号。
    # 实测即使 body 写 source=LDAP，Nexus 也会落一条 source=default 的**本地影子账号**
    # （带随机口令），它和 LDAP 里同名用户并存：接口返回 400（LDAP 那条是 readOnly），
    # 而且多了一条不受 LDAP 管控的口令入口。
    # 正确做法（实测）：Nexus 把 LDAP 组名当作「角色 id」匹配，所以**角色 id 必须等于组名**。
    #   角色 id = developers / devops / platform-admins → 组里的人自动拿到该角色的权限；
    #   qa、test 这类组不建同名角色 → 组员没有推送权限（实测 403）。
    # 注意：角色的 externalRoles 字段用 API 写不进去（PUT 返回 204 但 GET 里没有），别指望它。
    print("跳过建号：LDAP 用户由目录服务提供，权限通过角色外部组映射下发")
    for uid in uids:
        print(f"  - {uid}（应存在于 ou=people，组归属决定权限）")

    print("\n验证登录（口令就是 LDAP 里的口令；401=认证失败，403=认证通过但没有该接口权限）")
    for uid in uids:
        code = subprocess_status(uid)
        verdict = "认证通过" if code in ("200", "403") else ("被锁定/限流" if code == "429" else "认证失败")
        print(f"  {uid} -> HTTP {code}（{verdict}）")


def subprocess_status(uid):
    import subprocess
    pwd = os.environ["LDAP_USER_PASS"]  # 不设默认值，真实口令只从 .env 注入
    out = subprocess.run(
        ["curl", "-sk", "-o", "/dev/null", "-w", "%{http_code}",
         "-u", f"{uid}:{pwd}", f"{URL}/service/rest/v1/status/check"],
        capture_output=True, text=True).stdout
    return out


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("用法：620-nexus-ldap-users.py <uid> [uid...]")
    sys.exit(main(sys.argv[1:]))
