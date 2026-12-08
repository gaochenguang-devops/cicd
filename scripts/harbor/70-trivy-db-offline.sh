#!/usr/bin/env bash
# 70-trivy-db-offline.sh —— Harbor Trivy 漏洞库离线更新
#
# 为什么需要这个脚本：
#   Harbor 2.15.4 的 trivy-adapter 每次扫描前会检查 DB 是否过期，过期就联网拉
#   `trivy-db:2` 这个 OCI artifact（151 MB，解压 1.9 GB）。本环境实测：
#     - mirror.gcr.io（默认 repo 列表第一个）→ connection refused，纯等超时
#     - ghcr.io → manifest 秒回，但 blob 走 CDN 只有 84 KB/s
#     - SCANNER_TRIVY_TIMEOUT=5m0s，5 分钟只能下 25 MB，永远下不完
#   结果就是 DB 一直停在旧版本，扫描全部基于陈旧漏洞库。
#
#   本脚本用 16 线程 Range 并发把 blob 拉下来（实测 0.70 MB/s，151 MB 用 215 s），
#   校验 sha256 后直接灌进 trivy 的 cache 目录，再把 NextUpdate 推到远期、
#   关掉自动更新，从此扫描不再碰外网。
#
# 用法：
#   ./70-trivy-db-offline.sh status                  # 看当前库版本与是否过期
#   ./70-trivy-db-offline.sh download db             # 下载主库（OS 包漏洞）
#   ./70-trivy-db-offline.sh download java           # 下载 Java 库（jar 依赖）
#   ./70-trivy-db-offline.sh download all            # 两个都下
#   ./70-trivy-db-offline.sh import /root/_trivy_db.tar.gz          # 导入已下载的包
#   ./70-trivy-db-offline.sh import /root/_trivy_java_db.tar.gz java
#   ./70-trivy-db-offline.sh pin                     # 把 NextUpdate 推到远期（下次扫描不再联网）
#
# 真离线环境的标准流程（目标机完全不能上外网）：
#   1. 找一台能上网的机器：./70-trivy-db-offline.sh download all
#   2. 把 /root/_trivy_db.tar.gz、/root/_trivy_java_db.tar.gz 拷到目标机
#   3. 目标机：./70-trivy-db-offline.sh import <文件> [db|java]
#   4. 目标机：helm values 里设 trivy.skipUpdate / skipJavaDBUpdate = true（见文末）

set -euo pipefail

NS=${NS:-harbor}
STS=${STS:-harbor-trivy}
BASE=${BASE:-/data/harbor/trivy/trivy}
OWNER=${OWNER:-10000:10000}
WORK=${WORK:-/root/_trivy_offline}
THREADS=${THREADS:-16}

DB_REPO=aquasecurity/trivy-db
DB_TAG=2
DB_OUT=/root/_trivy_db.tar.gz
JAVA_REPO=aquasecurity/trivy-java-db
JAVA_TAG=1
JAVA_OUT=/root/_trivy_java_db.tar.gz

log() { printf '\033[36m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { printf '\033[31m[失败]\033[0m %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null || die "缺少命令：$1"; }

# ---------- 多线程 Range 下载 ----------
download_one() {
    local repo=$1 tag=$2 out=$3
    need python3
    log "下载 ${repo}:${tag} -> ${out}"
    python3 - "$repo" "$tag" "$out" "$THREADS" <<'PY'
import json, urllib.request, os, hashlib, time, threading, sys

repo, tag, out, nthread = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])

def tok():
    u = f"https://ghcr.io/token?scope=repository:{repo}:pull&service=ghcr.io"
    return json.load(urllib.request.urlopen(u, timeout=30))["token"]

t = tok()
req = urllib.request.Request(
    f"https://ghcr.io/v2/{repo}/manifests/{tag}",
    headers={"Authorization": f"Bearer {t}",
             "Accept": "application/vnd.oci.image.manifest.v1+json,"
                       "application/vnd.oci.image.index.v1+json"})
m = json.load(urllib.request.urlopen(req, timeout=30))
if "layers" not in m:                        # 多架构 index，取第一个子 manifest
    sub = m["manifests"][0]["digest"]
    req = urllib.request.Request(
        f"https://ghcr.io/v2/{repo}/manifests/{sub}",
        headers={"Authorization": f"Bearer {t}",
                 "Accept": "application/vnd.oci.image.manifest.v1+json"})
    m = json.load(urllib.request.urlopen(req, timeout=30))
layer = m["layers"][0]
size, dig = layer["size"], layer["digest"]
print(f"  layer={dig}  {size/1e6:.1f} MB  built={m.get('annotations',{}).get('org.opencontainers.image.created','-')}")

with open(out, "wb") as f:
    f.truncate(size)

chunk = size // nthread + 1
done = [0] * nthread
lock = threading.Lock()
t0 = time.time()

def worker(i):
    s = i * chunk
    e = min(s + chunk - 1, size - 1)
    if s >= size:
        return
    for attempt in range(6):
        try:
            r = urllib.request.Request(
                f"https://ghcr.io/v2/{repo}/blobs/{dig}",
                headers={"Authorization": f"Bearer {t}", "Range": f"bytes={s}-{e}"})
            with urllib.request.urlopen(r, timeout=300) as resp:
                data = resp.read()
            if len(data) != e - s + 1:
                raise IOError(f"short read {len(data)}/{e-s+1}")
            with open(out, "r+b") as f:
                f.seek(s)
                f.write(data)
            with lock:
                done[i] = len(data)
            return
        except Exception as ex:
            print(f"  chunk{i} 第{attempt+1}次失败: {type(ex).__name__} {ex}", flush=True)
            time.sleep(4)
    raise SystemExit(f"chunk {i} 重试耗尽")

ths = [threading.Thread(target=worker, args=(i,)) for i in range(nthread)]
for th in ths:
    th.start()
while any(th.is_alive() for th in ths):
    time.sleep(10)
    tot = sum(done)
    print(f"  {tot/1e6:6.0f}/{size/1e6:.0f} MB  {tot/1e6/max(time.time()-t0,0.1):.2f} MB/s", flush=True)
for th in ths:
    th.join()

h = hashlib.sha256()
with open(out, "rb") as f:
    for b in iter(lambda: f.read(1 << 20), b""):
        h.update(b)
ok = ("sha256:" + h.hexdigest()) == dig
print(f"  [{'OK' if ok else 'BAD'}] {out}  {os.path.getsize(out)/1e6:.1f} MB  耗时 {time.time()-t0:.0f}s")
sys.exit(0 if ok else 1)
PY
}

# ---------- 停止/启动扫描器 ----------
stop_scanner() {
    log "停止扫描器 ${NS}/${STS}（避免替换 DB 时文件被占用）"
    kubectl -n "$NS" scale statefulset "$STS" --replicas=0 >/dev/null
    kubectl -n "$NS" wait --for=delete "pod/${STS}-0" --timeout=120s 2>/dev/null || true
}

start_scanner() {
    log "启动扫描器"
    kubectl -n "$NS" scale statefulset "$STS" --replicas=1 >/dev/null
    kubectl -n "$NS" rollout status "statefulset/$STS" --timeout=240s
}

# ---------- 导入 ----------
import_one() {
    local file=$1 kind=${2:-auto}
    [ -f "$file" ] || die "找不到文件：$file"

    rm -rf "$WORK" && mkdir -p "$WORK"
    log "解包 $(basename "$file")"
    tar -xzf "$file" -C "$WORK"

    # 判断是主库还是 java 库：看解出来的 .db 文件名
    local db sub
    db=$(find "$WORK" -maxdepth 2 -name "*.db" | head -1)
    [ -n "$db" ] || die "包里没有 .db 文件，确认下载的是 trivy-db / trivy-java-db"
    if [ "$kind" = "auto" ]; then
        case "$(basename "$db")" in
            trivy-java.db) kind=java ;;
            *)             kind=db ;;
        esac
    fi
    if [ "$kind" = "java" ]; then sub=java-db; else sub=db; fi
    log "识别为 ${sub} 库（$(basename "$db")，$(du -h "$db" | cut -f1)）"

    stop_scanner

    local target="$BASE/$sub"
    if [ -d "$target" ]; then
        local bak="${target}.bak-$(date +%Y%m%d-%H%M%S)"
        mv "$target" "$bak"
        log "旧库已备份 -> $bak"
    fi
    mkdir -p "$target"

    # 包里文件可能是平铺的，也可能是 db/ 子目录，统一摊平
    find "$WORK" -maxdepth 2 -type f \( -name "*.db" -o -name "metadata.json" \) -exec cp {} "$target"/ \;

    # NextUpdate 推到远期：离线环境不让它下次扫描又去联网撞超时
    python3 - "$target/metadata.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
before = d.get("NextUpdate")
d["NextUpdate"] = "2027-06-30T00:00:00Z"
json.dump(d, open(p, "w"))
print(f"  NextUpdate: {before} -> 2027-06-30（不再自动联网）")
print(f"  UpdatedAt  : {d.get('UpdatedAt')}")
PY

    chown -R "$OWNER" "$target"
    ls -lh "$target"
    start_scanner
    log "导入完成，可以用 status 复核"
}

# ---------- 状态 ----------
status() {
    log "宿主机上的库文件"
    for d in db java-db; do
        if [ -f "$BASE/$d/metadata.json" ]; then
            printf '  %-8s ' "$d"
            python3 -c "
import json,sys,datetime
m=json.load(open('$BASE/$d/metadata.json'))
nu=m.get('NextUpdate','')
try:
    exp = datetime.datetime.strptime(nu[:19],'%Y-%m-%dT%H:%M:%S')
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    stale = '已过期（若不 skipUpdate 会尝试联网）' if exp < now else '有效'
except Exception:
    stale = '时间格式异常'
print('UpdatedAt=%s  NextUpdate=%s  %s' % (m.get('UpdatedAt'), nu, stale))
"
        else
            printf '  %-8s 不存在\n' "$d"
        fi
    done

    log "扫描器环境变量"
    kubectl -n "$NS" get statefulset "$STS" \
        -o jsonpath='{range .spec.template.spec.containers[0].env[*]}{.name}={.value}{"\n"}{end}' 2>/dev/null \
        | grep -E "SKIP_UPDATE|SKIP_JAVA|DB_REPOSITORY" || true

    log "扫描器 Pod"
    kubectl -n "$NS" get pod -l "app=harbor,component=trivy" 2>/dev/null || true
}

# ---------- pin：只改 metadata，不动文件 ----------
pin() {
    for d in db java-db; do
        [ -f "$BASE/$d/metadata.json" ] || continue
        python3 - "$BASE/$d/metadata.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["NextUpdate"] = "2027-06-30T00:00:00Z"
json.dump(d, open(p, "w"))
print(f"  {p} -> 2027-06-30")
PY
    done
    log "重启扫描器让新 metadata 生效"
    kubectl -n "$NS" rollout restart statefulset "$STS" >/dev/null
    kubectl -n "$NS" rollout status "statefulset/$STS" --timeout=240s
}

cmd=${1:-status}
case "$cmd" in
    status)   status ;;
    download)
        what=${2:-db}
        case "$what" in
            db)   download_one "$DB_REPO"   "$DB_TAG"   "$DB_OUT" ;;
            java) download_one "$JAVA_REPO" "$JAVA_TAG" "$JAVA_OUT" ;;
            all)  download_one "$DB_REPO"   "$DB_TAG"   "$DB_OUT"
                  download_one "$JAVA_REPO" "$JAVA_TAG" "$JAVA_OUT" ;;
            *)    die "download 只接受 db / java / all" ;;
        esac
        log "下载完成，可执行：$0 import <文件>"
        ;;
    import)   import_one "${2:?用法: $0 import <tar.gz> [db|java]}" "${3:-auto}" ;;
    pin)      pin ;;
    *)        sed -n '2,30p' "$0" ;;
esac