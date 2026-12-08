#!/usr/bin/env python3
"""把 Trivy 漏洞库 tar.gz 作为 OCI artifact 推进 Harbor。

Harbor 只认 registry v2 协议，这里手工做三步：
  1) 建 public 项目（已存在跳过）
  2) 上传两个 blob：一个伪造的 config（几十字节）+ 真实的 db.tar.gz
  3) PUT 一个 OCI manifest，layer 的 mediaType 必须是 trivy 期望的那两个之一

用法：
  HARBOR_USER=admin HARBOR_PASS=xxx python3 71-push-db-artifact.py \
      /root/_trivy_db.tar.gz trivy trivy-db 2
  HARBOR_USER=admin HARBOR_PASS=xxx python3 71-push-db-artifact.py \
      /root/_trivy_java_db.tar.gz trivy trivy-java-db 1

mediaType 自动按 repo 名判断：
  trivy-java-db -> application/vnd.aquasec.trivy.javadb.layer.v1.tar+gzip
  其他          -> application/vnd.aquasec.trivy.db.layer.v1.tar+gzip
"""
import base64
import hashlib
import json
import os
import sys
import urllib.error
import urllib.request

HARBOR_HOST = os.environ.get("HARBOR_HOST", "192.168.200.12:30090")
USER = os.environ.get("HARBOR_USER", "")
PASS = os.environ.get("HARBOR_PASS", "")

if len(sys.argv) < 5:
    print(__doc__)
    sys.exit(2)

FILE, PROJ, REPO, TAG = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
NAME = f"{PROJ}/{REPO}"
IS_JAVA = "java" in REPO
LAYER_TYPE = ("application/vnd.aquasec.trivy.javadb.layer.v1.tar+gzip" if IS_JAVA
              else "application/vnd.aquasec.trivy.db.layer.v1.tar+gzip")
TITLE = "javadb.tar.gz" if IS_JAVA else "db.tar.gz"


def basic():
    return "Basic " + base64.b64encode(f"{USER}:{PASS}".encode()).decode()


def api(method, path, body=None):
    h = {"Authorization": basic()}
    if body is not None:
        h["Content-Type"] = "application/json"
        body = json.dumps(body).encode()
    req = urllib.request.Request(f"http://{HARBOR_HOST}{path}", data=body, headers=h, method=method)
    try:
        r = urllib.request.urlopen(req, timeout=120)
        return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def token(scope):
    url = f"http://{HARBOR_HOST}/service/token?service=harbor-registry&scope={scope}"
    req = urllib.request.Request(url, headers={"Authorization": basic()})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)["token"]


def reg(method, path, data=None, headers=None, tok=None):
    h = {"Authorization": f"Bearer {tok}"} if tok else {"Authorization": basic()}
    if headers:
        h.update(headers)
    req = urllib.request.Request(f"http://{HARBOR_HOST}{path}", data=data, headers=h, method=method)
    try:
        r = urllib.request.urlopen(req, timeout=1800)
        return r.status, dict(r.headers), r.read()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read()


st, _ = api("POST", "/api/v2.0/projects", {
    "project_name": PROJ,
    "public": True,
    "metadata": {"public": "true", "auto_scan": "false", "prevent_vul": "false"},
})
print(f"1. 项目 {PROJ}: HTTP {st}{'（已存在）' if st == 409 else ''}")

size = os.path.getsize(FILE)
h = hashlib.sha256()
with open(FILE, "rb") as f:
    for b in iter(lambda: f.read(1 << 20), b""):
        h.update(b)
db_digest = "sha256:" + h.hexdigest()
print(f"2. {FILE}  {size/1e6:.1f} MB  {db_digest}")

cfg = json.dumps({"architecture": "unknown", "os": "unknown"}, separators=(",", ":")).encode()
cfg_digest = "sha256:" + hashlib.sha256(cfg).hexdigest()
tok = token(f"repository:{NAME}:push,pull")


def put_blob(data, digest, label):
    st, hd, bd = reg("POST", f"/v2/{NAME}/blobs/uploads/", tok=tok)
    if st != 202:
        sys.exit(f"   {label} 起上传失败: {st} {bd[:200]}")
    loc = hd.get("Location") or hd.get("location")
    if loc.startswith("http"):
        loc = loc.split(HARBOR_HOST, 1)[1]
    sep = "&" if "?" in loc else "?"
    st2, _, bd2 = reg("PUT", f"{loc}{sep}digest={digest}", data=data,
                      headers={"Content-Type": "application/octet-stream"}, tok=tok)
    print(f"   {label} -> HTTP {st2}")
    if st2 not in (201, 202, 204):
        sys.exit(f"   失败: {bd2[:300]}")


print("3. 上传 config blob")
put_blob(cfg, cfg_digest, "config")
print("4. 上传库文件（内网很快）")
with open(FILE, "rb") as f:
    put_blob(f, db_digest, TITLE)

manifest = {
    "schemaVersion": 2,
    "mediaType": "application/vnd.oci.image.manifest.v1+json",
    "config": {
        "mediaType": "application/vnd.oci.image.config.v1+json",
        "digest": cfg_digest,
        "size": len(cfg),
    },
    "layers": [{
        "mediaType": LAYER_TYPE,
        "digest": db_digest,
        "size": size,
        "annotations": {"org.opencontainers.image.title": TITLE},
    }],
    "annotations": {
        "org.opencontainers.image.title": REPO,
        "org.opencontainers.image.description": "Trivy DB mirrored from ghcr.io/aquasecurity",
        "org.opencontainers.image.source": f"ghcr.io/aquasecurity/{REPO}",
    },
}
print("5. 推 manifest")
st, hd, bd = reg("PUT", f"/v2/{NAME}/manifests/{TAG}", data=json.dumps(manifest).encode(),
                 headers={"Content-Type": "application/vnd.oci.image.manifest.v1+json"}, tok=tok)
if st != 201:
    sys.exit(f"   失败 {st}: {bd[:400]}")
print(f"   HTTP 201  digest={hd.get('Docker-Content-Digest')}")

st, _, bd = reg("GET", f"/v2/{NAME}/manifests/{TAG}",
                headers={"Accept": "application/vnd.oci.image.manifest.v1+json"}, tok=tok)
print(f"6. 回读 HTTP {st}，layer mediaType={json.loads(bd)['layers'][0]['mediaType']}")
print(f"\n完成：{HARBOR_HOST}/{NAME}:{TAG}")
print(f"trivy 用法：--db-repository {HARBOR_HOST}/{NAME}:{TAG}（HTTP 要加 --insecure）")