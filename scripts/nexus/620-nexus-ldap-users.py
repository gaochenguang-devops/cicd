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
    existing = {u["userId"]: u for u in api("GET", "/service/rest/v1/security/users")[1]}
    for uid in uids:
        if uid in existing:
            print(f"= {uid} 已存在（source={existing[uid].get('source')}）")
            continue
        api("POST", "/service/rest/v1/security/users", {
            "userId": uid,
            "firstName": uid,
            "lastName": "corp",
            "emailAddress": f"{uid}@corp.local",
            # 关键：source=LDAP 表示口令交给 LDAP 校验。
            # 注意：接口仍要求 password 非空（实测 400 must not be empty），
            # 这里塞一次性随机串，Nexus 对 LDAP 用户不会拿它做校验。
            "source": "LDAP",
            "status": "active",
            "password": secrets.token_urlsafe(24),
            "roles": [ROLE],
        })
        print(f"+ {uid}（LDAP 用户，角色 {ROLE}）")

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
