#!/usr/bin/env python3
"""610-bootstrap-nexus.py —— Nexus 首次初始化（幂等，可重跑）

做四件事：
  1) 改掉随机生成的 admin 口令，落到 /root/.nexus.env（600）
  2) 建 Maven 三个仓库：maven-central(proxy) / maven-releases, maven-snapshots(hosted) / maven-public(group)
  3) 配 LDAP：corp.local 的 ou=people 用户 + ou=groups 组（LDAP 组名直接当角色名）
  4) 建 CI 用的本地账号 svc-jenkins，只给 Maven 部署权限

用法（在服务器上）：
  INIT_PASS=$(kubectl -n nexus exec deploy/nexus -- cat /nexus-data/admin.password)
  INIT_PASS=$INIT_PASS LDAP_BIND_PASS='...' python3 610-bootstrap-nexus.py
"""
import base64
import json
import os
import secrets
import string
import ssl
import subprocess
import sys
import urllib.error
import urllib.request

URL = os.environ.get("NEXUS_URL", "https://nexus.corp.local")
INIT_PASS = os.environ.get("INIT_PASS", "").strip()
LDAP_BIND_PASS = os.environ["LDAP_BIND_PASS"]
ENV_FILE = os.environ.get("NEXUS_ENV_FILE", "/root/.nexus.env")
LDAP_HOST = os.environ.get("LDAP_HOST", "192.168.200.12")

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE


def api(method, path, payload=None, user="admin", auth_pass=None, ok=(200, 201, 204), raw=None):
    url = URL.rstrip("/") + path
    if raw is not None:
        data = raw.encode()
    else:
        data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", "Basic " + base64.b64encode(f"{user}:{auth_pass}".encode()).decode())
    req.add_header("Accept", "application/json")
    if data:
        # 改口令接口只认 text/plain，传 JSON 会 415（实测）
        req.add_header("Content-Type", "text/plain" if raw is not None else "application/json")
    try:
        with urllib.request.urlopen(req, context=CTX, timeout=60) as r:
            body = r.read().decode() or "{}"
            return r.status, (json.loads(body) if body.strip().startswith(("{", "[")) else body)
    except urllib.error.HTTPError as e:
        body = e.read().decode()
        if e.code in ok:
            return e.code, body
        raise SystemExit(f"[HTTP {e.code}] {method} {path}\n{body[:800]}")


def gen_pass(n=20):
    alphabet = string.ascii_letters + string.digits + "!@#%^*-_=+"
    return "".join(secrets.choice(alphabet) for _ in range(n))


def load_env():
    d = {}
    if os.path.exists(ENV_FILE):
        for line in open(ENV_FILE):
            if "=" in line:
                k, v = line.rstrip("\n").split("=", 1)
                d[k] = v
    return d


def save_env(d):
    os.makedirs(os.path.dirname(ENV_FILE) or ".", exist_ok=True)
    with open(ENV_FILE, "w") as f:
        for k, v in d.items():
            f.write(f"{k}={v}\n")
    os.chmod(ENV_FILE, 0o600)


def main():
    env = load_env()
    admin_pass = env.get("NEXUS_ADMIN_PASS")

    # ---- 1. admin 口令：第一次用 admin.password，之后复用 .nexus.env ----
    if admin_pass:
        try:
            api("GET", "/service/rest/v1/status/check", auth_pass=admin_pass)
            print("[1/4] admin 口令已是初始化后的值，跳过")
        except SystemExit:
            print("[!] .nexus.env 里的 admin 口令连不上，需要人工确认")
            raise
    else:
        if not INIT_PASS:
            sys.exit("需要 INIT_PASS（kubectl -n nexus exec deploy/nexus -- cat /nexus-data/admin.password）")
        api("GET", "/service/rest/v1/status/check", auth_pass=INIT_PASS)
        admin_pass = gen_pass()
        api("PUT", "/service/rest/v1/security/users/admin/change-password",
            auth_pass=INIT_PASS, raw=admin_pass)
        env["NEXUS_ADMIN_PASS"] = admin_pass
        env.setdefault("NEXUS_URL", URL)
        save_env(env)
        print(f"[1/4] admin 口令已改，写入 {ENV_FILE}(600)")

    # ---- 1.5 EULA（不接这一步，仓库读写全是 403）----
    st, eula = api("GET", "/service/rest/v1/system/eula", auth_pass=admin_pass)
    if not eula.get("accepted"):
        # 注意：必须把 disclaimer 原文回传，只发 {"accepted":true} 会 500 Invalid EULA disclaimer
        api("POST", "/service/rest/v1/system/eula",
            {"accepted": True, "disclaimer": eula["disclaimer"]}, auth_pass=admin_pass)
        print("[1.5] 已接受社区版 EULA")
    else:
        print("[1.5] EULA 已接受，跳过")

    # ---- 2. Maven 仓库 ----
    existing = {r["name"] for r in api("GET", "/service/rest/v1/repositories", auth_pass=admin_pass)[1]}

    def make(path, body):
        if body["name"] in existing:
            print(f"    = {body['name']} 已存在")
            return
        api("POST", path, body, auth_pass=admin_pass, ok=(200, 201, 204, 400))
        print(f"    + {body['name']}")

    print("[2/4] Maven 仓库")
    make("/service/rest/v1/repositories/maven/proxy", {
        "name": "maven-central", "online": True,
        "storage": {"blobStoreName": "default", "strictContentTypeValidation": True},
        "proxy": {"remoteUrl": "https://repo1.maven.org/maven2/", "contentMaxAge": 1440, "metadataMaxAge": 1440},
        "negativeCache": {"enabled": True, "timeToLive": 1440},
        "httpClient": {"blocked": False, "autoBlock": True,
                       "connection": {"retries": 0, "timeout": 120,
                                      "enableCircularRedirects": False, "enableCookies": False}},
        "maven": {"versionPolicy": "RELEASE", "layoutPolicy": "PERMISSIVE", "contentDisposition": "ATTACHMENT"},
    })
    make("/service/rest/v1/repositories/maven/hosted", {
        "name": "maven-releases", "online": True,
        "storage": {"blobStoreName": "default", "strictContentTypeValidation": True, "writePolicy": "ALLOW_ONCE"},
        "maven": {"versionPolicy": "RELEASE", "layoutPolicy": "PERMISSIVE", "contentDisposition": "ATTACHMENT"},
    })
    make("/service/rest/v1/repositories/maven/hosted", {
        "name": "maven-snapshots", "online": True,
        "storage": {"blobStoreName": "default", "strictContentTypeValidation": True, "writePolicy": "ALLOW"},
        "maven": {"versionPolicy": "SNAPSHOT", "layoutPolicy": "PERMISSIVE", "contentDisposition": "ATTACHMENT"},
    })
    make("/service/rest/v1/repositories/maven/group", {
        "name": "maven-public", "online": True,
        "storage": {"blobStoreName": "default", "strictContentTypeValidation": True},
        "group": {"memberNames": ["maven-releases", "maven-snapshots", "maven-central"]},
    })

    # ---- 3. LDAP ----
    print("[3/4] LDAP 认证源 corp-ldap")
    ldaps = api("GET", "/service/rest/v1/security/ldap", auth_pass=admin_pass)[1]
    body = {
        "name": "corp-ldap", "protocol": "ldap", "host": LDAP_HOST, "port": 389,
        "searchBase": "dc=corp,dc=local",
        "authScheme": "SIMPLE",
        "authUsername": "cn=admin,dc=corp,dc=local", "authPassword": LDAP_BIND_PASS,
        "connectionTimeoutSeconds": 30,
        "connectionRetryDelaySeconds": 30,
        "maxIncidentsCount": 3,
        # 关键：Nexus 用 JNDI，user/group 的 base DN 是「相对 searchBase」的。
        # 写成绝对 DN（ou=people,dc=corp,dc=local）会被拼成 ...dc=corp,dc=local,dc=corp,dc=local，
        # 报 LDAP error 32 No Such Object（实测踩过）。
        "userBaseDn": "ou=people", "userSubtree": True,
        "userObjectClass": "inetOrgPerson", "userFilter": "",
        "userIdAttribute": "uid", "userRealNameAttribute": "cn", "userEmailAddressAttribute": "mail",
        "userPasswordAttribute": "",
        "ldapGroupsAsRoles": True, "groupType": "static",
        "groupBaseDn": "ou=groups", "groupSubtree": True,
        "groupObjectClass": "groupOfNames", "groupIdAttribute": "cn",
        "groupMemberAttribute": "member",
        "groupMemberFormat": "uid=${username},ou=people,dc=corp,dc=local",
        "userMemberOfAttribute": "",
    }
    if any(l.get("name") == "corp-ldap" for l in ldaps):
        api("PUT", "/service/rest/v1/security/ldap/corp-ldap", body, auth_pass=admin_pass)
        print("    ~ corp-ldap 已存在，已更新")
    else:
        api("POST", "/service/rest/v1/security/ldap", body, auth_pass=admin_pass)
        print("    + corp-ldap")

    # ---- 4. CI 本地账号 + 部署角色 ----
    print("[4/4] CI 账号 svc-jenkins")
    privs = [
        "nx-repository-view-maven2-maven-releases-add",
        "nx-repository-view-maven2-maven-releases-edit",
        "nx-repository-view-maven2-maven-releases-read",
        "nx-repository-view-maven2-maven-snapshots-add",
        "nx-repository-view-maven2-maven-snapshots-edit",
        "nx-repository-view-maven2-maven-snapshots-read",
        "nx-repository-view-maven2-maven-public-read",
    ]
    roles = {r["id"] for r in api("GET", "/service/rest/v1/security/roles", auth_pass=admin_pass)[1]}
    if "nx-maven-deployer" not in roles:
        api("POST", "/service/rest/v1/security/roles", {
            "id": "nx-maven-deployer", "name": "nx-maven-deployer",
            "description": "可向 maven-releases/snapshots 读写，可读 maven-public",
            "privileges": privs, "roles": [],
        }, auth_pass=admin_pass)
        print("    + 角色 nx-maven-deployer")

    users = {u["userId"] for u in api("GET", "/service/rest/v1/security/users", auth_pass=admin_pass)[1]}
    svc_pass = env.get("NEXUS_SVC_PASS")
    if "svc-jenkins" not in users:
        svc_pass = gen_pass(24)
        api("POST", "/service/rest/v1/security/users", {
            "userId": "svc-jenkins", "firstName": "Jenkins", "lastName": "Service",
            "emailAddress": "svc-jenkins@corp.local", "source": "default", "status": "active",
            "password": svc_pass, "roles": ["nx-anonymous", "nx-maven-deployer"],
        }, auth_pass=admin_pass)
        env["NEXUS_SVC_PASS"] = svc_pass
        save_env(env)
        print("    + 用户 svc-jenkins（口令写入 .nexus.env）")
    else:
        print("    = 用户 svc-jenkins 已存在")

    print("\n完成。校验：")
    print(f"  curl -s -o /dev/null -w '%{{http_code}}' -u svc-jenkins:*** {URL}/service/rest/v1/status")


if __name__ == "__main__":
    sys.exit(main())
