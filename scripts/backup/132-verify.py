#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
132-verify.py —— 备份可用性校验（不是看文件在不在，是看能不能恢复）

为什么用 Python 不用 bash：
  这套环境的 zstd / kubectl 在管道被提前关闭时会持有写端不退，
  bash 会永远等 EOF（实测卡死两次，wchan=pipe_read）。
  Python 的 subprocess 自己读管道，且有 timeout，不会再出现这种挂死。

用法：
  python3 132-verify.py --latest
  python3 132-verify.py --from /home/backup/20261212-115558
  python3 132-verify.py --latest --fast     # 跳过 registry 的 sha256（快 2 分钟）

退出码：0 全通过；1 有失败
"""
import argparse
import glob
import os
import shutil
import subprocess
import sys

DEST = os.environ.get("BACKUP_DEST", "/backup")
KEYFILE = "/root/.backup.key"
PASS = 0
FAIL = 0
TMP = "/tmp/verify-py"


def ok(msg):
    global PASS
    PASS += 1
    print(f"  \u2713 {msg}", flush=True)


def bad(msg):
    global FAIL
    FAIL += 1
    print(f"  \u2717 {msg}", flush=True)


def note(msg):
    print(f"  \u00b7 {msg}", flush=True)


def hdr(msg):
    print(f"\n== {msg} ==", flush=True)


def run(cmd, timeout=120, stdin_file=None):
    """跑外部命令，返回 (rc, stdout+stderr)。永不抛异常、永不挂死。"""
    fh = None
    try:
        if stdin_file:
            fh = open(stdin_file, "rb")
        p = subprocess.run(cmd, stdin=fh, stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, timeout=timeout)
        return p.returncode, p.stdout.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        return 124, f"[timeout {timeout}s]"
    except FileNotFoundError:
        return 127, f"[命令不存在] {cmd[0]}"
    except Exception as e:  # noqa: BLE001
        return 1, f"[异常] {e}"
    finally:
        if fh:
            fh.close()


def du(path):
    rc, out = run(["du", "-sh", path], timeout=60)
    return out.split()[0] if rc == 0 and out.split() else "?"


def kubectl(args, timeout=60, stdin_file=None):
    return run(["kubectl"] + args, timeout=timeout, stdin_file=stdin_file)


def pod_prefix(ns, prefix):
    rc, out = kubectl(["-n", ns, "get", "pod", "--no-headers"], timeout=30)
    if rc != 0:
        return None
    for line in out.splitlines():
        name = line.split()[0] if line.split() else ""
        if name.startswith(prefix):
            return name
    return None


def check_sums(src, fast):
    hdr("1. 文件完整性（sha256）")
    manifest = os.path.join(src, "checksums.sha256")
    if not os.path.isfile(manifest):
        bad("缺 checksums.sha256")
        return
    lines = open(manifest, encoding="utf-8", errors="replace").read().splitlines()
    total = len(lines)
    if fast:
        lines = [ln for ln in lines if "./registry/" not in ln]
    work = os.path.join(TMP, "sum-in.txt")
    open(work, "w", encoding="utf-8").write("\n".join(lines) + "\n")
    rc, out = run(["sha256sum", "-c", work], timeout=2400)
    # sha256sum -c 的 cwd 必须是备份根
    if rc == 124:
        bad("sha256 校验超时（2400s）")
        return
    okn = sum(1 for ln in out.splitlines() if ln.endswith(": OK"))
    badn = [ln for ln in out.splitlines() if ln and not ln.endswith(": OK")]
    if okn > 0 and not badn:
        extra = f"，已跳过 registry 的 {total - len(lines)} 条" if fast else ""
        ok(f"{okn} 个文件校验通过（清单共 {total} 条{extra}）")
    else:
        bad(f"{okn} 个通过，{len(badn)} 个异常")
        for ln in badn[:3]:
            print(f"     {ln}")


def check_etcd(src):
    hdr("2. etcd 快照可解析")
    snap = os.path.join(src, "etcd", "etcd-snapshot.db")
    if not os.path.isfile(snap):
        note("本份不含 etcd 层")
        return
    rc, out = kubectl(["-n", "kube-system", "get", "pod", "--no-headers"], timeout=30)
    etcd_pod = None
    for line in out.splitlines():
        if line.startswith("etcd-"):
            etcd_pod = line.split()[0]
            break
    if not etcd_pod:
        bad("找不到 etcd Pod")
        return
    staged = "/var/lib/etcd/_verify.db"
    try:
        shutil.copyfile(snap, staged)
    except Exception as e:  # noqa: BLE001
        bad(f"无法复制快照到 {staged}：{e}")
        return
    rc, out = kubectl(["-n", "kube-system", "exec", etcd_pod, "-c", "etcd", "--",
                       "etcdctl", "snapshot", "status", staged], timeout=90)
    try:
        os.remove(staged)
    except OSError:
        pass
    low = out.lower()
    # etcdctl 3.5.x 的 status 输出是 CSV，并带一行 Deprecated 提示，
    # 不含 "revision" 字样，所以用 rc + 体积/哈希特征判断
    if rc == 0 and ("mb" in low or "revision" in low or "hash" in low):
        ok("快照有效：" + out.replace("\n", " ")[:110])
    else:
        bad("etcdctl 无法解析：" + out.replace("\n", " ")[:100])


DB_MAP = {
    "harbor": ("harbor", "harbor-database"),
    "keycloak": ("keycloak", "keycloak-db"),
    "openproject": ("openproject", "openproject-db"),
    "sonar": ("sonar", "sonar-db"),
    "artifactory": ("artifactory", "artifactory-db"),
}


def check_db(src):
    hdr("3. 数据库 dump 可列出对象")
    dbdir = os.path.join(src, "db")
    if not os.path.isdir(dbdir):
        note("本份不含 db 层")
        return
    for f in sorted(glob.glob(os.path.join(dbdir, "*.dump"))):
        name = os.path.basename(f)[:-5]
        if name not in DB_MAP:
            continue
        ns, prefix = DB_MAP[name]
        pod = pod_prefix(ns, prefix)
        if not pod:
            bad(f"{name}：数据库 Pod 不在，无法校验")
            continue
        # 不用 stdin 喂 pg_restore：kubectl exec -i 在部分 Pod 上不转发 EOF，
        # 会一直等下去（harbor 实测 180s 超时）。改成先 kubectl cp 再本地读文件。
        container = ["-c", "database"] if name == "harbor" else []
        remote = "/tmp/_verify.dump"
        rc, out = run(["kubectl", "cp", f, f"{ns}/{pod}:{remote}"] + container, timeout=180)
        if rc != 0:
            bad(f"{name}：kubectl cp 失败（{out.strip()[:60]}）")
            continue
        rc, out = kubectl(["-n", ns, "exec", pod] + container + ["--", "pg_restore", "-l", remote],
                          timeout=120)
        kubectl(["-n", ns, "exec", pod] + container + ["--", "rm", "-f", remote], timeout=30)
        cnt = out.count("TABLE DATA")
        if rc == 0 and cnt > 0:
            ok(f"{name}：{cnt} 张表数据可恢复")
        else:
            bad(f"{name}：pg_restore 列不出对象（rc={rc}，{out.strip()[:60]}）")


def check_fs(src):
    hdr("4. 文件卷 tar 可读")
    fsdir = os.path.join(src, "fs")
    if not os.path.isdir(fsdir):
        note("本份不含 fs 层")
        return
    for f in sorted(glob.glob(os.path.join(fsdir, "*.tar.zst"))):
        name = os.path.basename(f)
        rc, out = run(["tar", "-I", "zstd", "-tf", f], timeout=900)
        cnt = len(out.splitlines())
        if rc == 0 and cnt > 0:
            ok(f"{name}：{cnt} 个条目，解列通过")
        else:
            bad(f"{name}：解列失败（rc={rc}）")


def check_gitlab(src):
    hdr("5. GitLab 备份包")
    gdir = os.path.join(src, "gitlab")
    if not os.path.isdir(gdir):
        note("本份不含 gitlab 层")
        return
    tars = glob.glob(os.path.join(gdir, "*_gitlab_backup.tar"))
    if not tars:
        bad("目录里没有 *_gitlab_backup.tar")
    for f in tars:
        rc, out = run(["tar", "-tf", f], timeout=180)
        has_db = any(ln.startswith("db/") for ln in out.splitlines())
        if rc == 0 and has_db:
            ok(f"{os.path.basename(f)}：含 db/（{len(out.splitlines())} 条目）")
        else:
            bad(f"{os.path.basename(f)}：结构异常")
    if os.path.isfile(os.path.join(gdir, "gitlab-secrets.json")):
        ok("gitlab-secrets.json 在")
    else:
        bad("缺 gitlab-secrets.json（恢复后 CI 变量会废）")


def check_enc(src):
    hdr("6. 加密件可解密")
    if not os.path.isfile(KEYFILE):
        bad(f"本机没有 {KEYFILE}，无法验证加密件")
        return
    cands = ["k8s/secrets.yaml.enc", "k8s/pki.tar.gz.enc", "config/sensitive.tar.gz.enc"]
    found = 0
    for rel in cands:
        f = os.path.join(src, rel)
        if not os.path.isfile(f):
            continue
        found += 1
        outfile = os.path.join(TMP, "dec.out")
        rc, out = run(["openssl", "enc", "-d", "-aes-256-cbc", "-pbkdf2",
                       "-iter", "100000", "-salt", "-pass", f"file:{KEYFILE}",
                       "-in", f, "-out", outfile], timeout=120)
        if rc == 0 and os.path.getsize(outfile) > 0:
            ok(f"{os.path.basename(f)}：解密正常（{du(outfile)}）")
        else:
            bad(f"{os.path.basename(f)}：解密失败（钥匙不对？{out.strip()[:60]}）")
    if found == 0:
        note("本份不含加密件")


def check_registry(src):
    hdr("7. Harbor 镜像层")
    rdir = os.path.join(src, "registry")
    if not os.path.isdir(rdir):
        note("本份不含 registry 层")
        return
    n = 0
    for root, _dirs, files in os.walk(rdir):
        if os.sep + "blobs" + os.sep in root + os.sep:
            n += len(files)
    if n > 0:
        ok(f"blob 文件 {n} 个，逻辑体积 {du(rdir)}")
    else:
        bad("registry 目录里没有 blob")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--latest", action="store_true")
    ap.add_argument("--from", dest="frm")
    ap.add_argument("--fast", action="store_true")
    ap.add_argument("--only", help="只跑某一节：sum|etcd|db|fs|gitlab|enc|registry")
    args = ap.parse_args()

    if args.frm:
        src = args.frm.rstrip("/")
    elif args.latest:
        cands = sorted(glob.glob(os.path.join(DEST, "20*")), reverse=True)
        if not cands:
            print(f"{DEST} 下没有备份目录")
            return 2
        # 定时任务会分不同日期只跑某一层，最新目录可能只含 config。
        # 所以优先挑"含 db 层"的最近一份，避免把分层备份误判成失败。
        picked = None
        for c in cands:
            if os.path.isdir(os.path.join(c, "db")):
                picked = c
                break
        if picked is None:
            picked = cands[0]
            print(f"注意：没有含 db 层的备份，退回最新目录 {os.path.basename(picked)}")
        src = picked
    else:
        print("用 --latest 或 --from <目录>")
        return 2

    if not os.path.isdir(src):
        print(f"目录不存在：{src}")
        return 2

    os.makedirs(TMP, exist_ok=True)
    print(f"校验目标：{src}")
    print(f"体积：{du(src)}   开始：{subprocess.run(['date','+%F %T'],capture_output=True,text=True).stdout.strip()}")

    # sha256sum -c 需要相对路径，切到备份根执行
    only = (args.only or "").lower()
    def want(x):
        return (not only) or only == x

    if want("sum"):
        cwd = os.getcwd()
        os.chdir(src)
        try:
            check_sums(src, args.fast)
        finally:
            os.chdir(cwd)

    if want("etcd"):
        check_etcd(src)
    if want("db"):
        check_db(src)
    if want("fs"):
        check_fs(src)
    if want("gitlab"):
        check_gitlab(src)
    if want("enc"):
        check_enc(src)
    if want("registry"):
        check_registry(src)

    print("\n" + "=" * 46)
    print(f" 通过 {PASS} 项，失败 {FAIL} 项")
    print("=" * 46)
    if FAIL > 0:
        print("有不通过项：这份备份不要用来做灾难恢复，先查原因。")
        return 1
    print("结论：这份备份可用于恢复。")
    print("建议：每季度挑一个组件做真实恢复（见文档第 8 章）。")
    return 0


if __name__ == "__main__":
    sys.exit(main())