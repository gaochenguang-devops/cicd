#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
仓库泄露扫描器（凭据 + 内部信息），上传 GitHub 前跑一遍。

用法：
  python scripts/secrets/scan.py                # 扫全仓
  python scripts/secrets/scan.py docs           # 只扫某个目录
  python scripts/secrets/scan.py --only secret  # 只看凭据类（默认两类都看）
  python scripts/secrets/scan.py --verbose      # 打印每一条命中（默认只打前几条）

判定：
  SECRET    真凭据（.env 里的值以原形/URL 编码/转义形态出现，或命中私钥、JWT、云厂商 key 等模式）
  INTERNAL  内部架构信息（内网 IP、内部域名、机器人名、账号名、真实人名），不是口令但会暴露内网
  OK        模板占位（<REPLACE_ME> / ${VAR} / __VAR__ / xxxx / … 遮罩），不计入告警

退出码：0 干净（可能只有 INTERNAL）；1 有 SECRET；2 环境错误。
"""

import argparse
import base64
import os
import re
import sys
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))

TEXT_EXT = {".md", ".yaml", ".yml", ".sh", ".py", ".json", ".txt", ".conf",
            ".groovy", ".ps1", ".rb", ".yml", ".Jenkinsfile", ""}

SECRET_PATTERNS = [
    ("私钥块", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("kubeconfig", re.compile(r"(?:certificate-authority-data|client-key-data):\s*[A-Za-z0-9+/=]{20,}")),
    ("JWT", re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{6,}")),
    ("GitHub token", re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}")),
    ("AWS AK", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("钉钉 token", re.compile(r"access_token=[0-9a-f]{32,}")),
    ("钉钉加签密钥", re.compile(r"SEC[0-9a-f]{32,}")),
    ("GitLab PAT", re.compile(r"glpat-[A-Za-z0-9_-]{15,}")),
    ("Sonar token", re.compile(r"squ_[0-9a-f]{30,}")),
    ("URL 带口令", re.compile(r"(?:https?|ldap|ssh)://[^\s:/@\"']+:[^\s:/@\"']{3,}@")),
    ("Basic Auth 明文", re.compile(r"-u\s+\"[A-Za-z0-9._-]+:[^\s\"'$<{]{4,}\"|-u\s+[A-Za-z0-9._-]+:[^\s\"'$<{\u4e00-\u9fff]{4,}")),
    ("赋值型口令", re.compile(r"(?i)\b(password|passwd|secret|token|api[_-]?key)\s*[:=]\s*[^\s\"'$,]{6,}")),
]

# 看起来就不是秘密的值：占位、变量名、代码表达式、纯模板
WEAK = re.compile(
    r"(?:"
    r"<.*?>|"                      # <TOKEN>
    r"\$\{.*?\}|__[A-Z0-9_]+__|"   # 占位符
    r"[A-Z][A-Z0-9_]{2,}|"         # TOKEN / SSH_PASSWORD 这类变量名
    r"[A-Za-z_][\w.]*\(.*|"         # os.environ.get(...)
    r"[A-Za-z_]\w*\[.*|"           # headers[...]
    r".*REPLACE.*|.*xxxx.*|.*XXXX.*|.*…|.*\.\.\."
    r")"
)

# 允许出现在文档里的弱口令/示例词
BENIGN_WORDS = {"password", "passwd", "secret", "token", "changeme", "admin", "root",
                "redacted", "masked", "hidden", "密码", "口令", "verification", "failed", "error", "required"}

# 纯 shell 变量引用充当口令：$PW / ${PW} / $(kubectl ... | base64 -d)
# 这类值在运行时才展开，仓库里没有明文，不能算泄露
SHELL_VAR = re.compile(
    r"^\$(?:\{[A-Za-z_][A-Za-z0-9_]*\}|\([^)]*\)|[A-Za-z_][A-Za-z0-9_]*)$"
)


def cred_is_var(hit):
    """URL 内嵌口令、或 -u 'user:pass' 里的口令段若只是 shell 变量引用，就不是明文。"""
    m = re.match(r"^(?:[a-z]+://)?[^\s:/@\"']+:([^\s:/@\"']+)@", hit, re.I)
    if not m:
        m = re.match(r"^-u\s+\"?[A-Za-z0-9._-]+:([^\s\"']+)\"?$", hit)
    return bool(m and SHELL_VAR.match(m.group(1)))


# 文档/手册里通用的演示账号（curl 官方示例就是 -u user:pass）
DEMO_USERS = {"user", "username", "user1", "admin", "demo", "u", "your-user", "youruser"}
DEMO_PASSES = {"pass", "password", "passwd", "pwd", "secret", "xxx", "xxx123", "***", "admin"}


def basic_auth_is_demo(hit):
    """-u user:pass 这类通用占位示例，不是某个环境的真凭据。
    命中串可能带 markdown 反引号或全角括号，先剥掉包裹再判断。"""
    m = re.match(r"^-u\s+[\"`]?([A-Za-z0-9._-]+):([^\s\"'`:）)】]+)", hit)
    return bool(m and m.group(1).lower() in DEMO_USERS and m.group(2).lower() in DEMO_PASSES)

# 名字里带吃口令样关键字、但语义上不是凭据的取值：集群令牌名、URL 模板、中文说明……
BENIGN_HIT_WORDS = ("initial-cluster-token", "cluster-token", "csrf-token", "token_type",
                    "tokenize", "tokenizer", "tokens_limit")

INTERNAL_PATTERNS = [
    ("内网 IP", re.compile(r"\b(?:10|172|192)\.\d{1,3}\.\d{1,3}\.\d{1,3}\b")),
    ("内部域名", re.compile(r"\b[a-z0-9-]+\.corp\.local\b")),
]

MASK_HINTS = ("<REPLACE_ME>", "<TOKEN>", "${", "__", "xxxx", "XXXX", "…", "...",
              "REPLACE", "REPLACE_ME", "your", "example", "$VAR", "****")


def load_env():
    path = os.path.join(ROOT, ".env")
    vals = {}
    if not os.path.isfile(path):
        return vals
    with open(path, "r", encoding="utf-8-sig") as f:
        for line in f:
            s = line.strip()
            if not s or s.startswith("#") or "=" not in s:
                continue
            k, v = s.split("=", 1)
            v = v.strip().strip('"').strip("'")
            if len(v) < 8 or v.lower() in ("admin", "root", "password", "true"):
                continue
            # .env 里写的是变量引用而不是值（KIALI_PASS=${GATEWAY_BASIC_PASS}）：
            # 这不是明文，而且 ${...} 恰恰是文档里该出现的占位符形态，当敏感值匹配必然误报
            if re.match(r"^\$(?:\{[^}]*\}|[A-Za-z_][A-Za-z0-9_]*)$", v):
                continue
            if not re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k.strip()):
                continue
            # 值本身就能判定「不是凭据」的三类，直接跳过——否则任何文档里写到这个
            # 命名空间名/镜像仓库域名都会被判成泄露（docs 迁移时误报过 280 处）：
            #   maven-demo、cattle-system      → 纯小写标识（K8s 对象名），不含数字
            #   harbor.corp.local              → 纯小写域名，同上
            #   https://gitlab.corp.local      → URL 且不带 user:pass@
            #   192.168.200.210                → IP
            # 含数字/大写/符号的值仍照常入库匹配（平台令牌、含符号的口令、32 位 hex）
            if (re.match(r"^[a-z][a-z.-]*$", v)                          # maven-demo / harbor.corp.local
                    or re.match(r"^https?://[^@]*$", v)                  # 不带 user:pass@ 的 URL
                    or re.match(r"^\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?$", v)  # IP / IP:port
                    or re.match(r"^(?:[a-z0-9-]+\.)+[a-z0-9-]+(?::\d+)?$", v)):  # host[:port]
                continue
            vals[k.strip()] = v
    return vals


def variants(v):
    """同一个凭据可能出现的几种形态。"""
    out = {v}
    out.add(urllib.parse.quote(v, safe=""))
    out.add(urllib.parse.quote_plus(v))
    out.add(v.replace("!", "\\!").replace("$", "\\$"))
    b = base64.b64encode(v.encode()).decode()
    out.add(b)
    return {x for x in out if len(x) >= 4}


SKIP_DIRS = {
    ".git", "node_modules", "__pycache__", ".venv", ".env", "site-packages",
    ".idea", ".vscode", ".tmp", "rendered", "dist", "target", ".secrets",
}


def walk(targets):
    for t in targets:
        p = t if os.path.isabs(t) else os.path.join(ROOT, t)
        if os.path.isfile(p):
            yield p
            continue
        for dp, dns, fns in os.walk(p):
            dns[:] = [d for d in dns if d not in SKIP_DIRS]
            for fn in fns:
                fp = os.path.join(dp, fn)
                if os.path.splitext(fn)[1].lower() in TEXT_EXT:
                    yield fp


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("targets", nargs="*", help="目录或文件，默认全仓")
    ap.add_argument("--only", choices=["secret", "internal"])
    ap.add_argument("--verbose", action="store_true")
    ap.add_argument("--show", type=int, default=6, help="每类最多展示几条")
    ap.add_argument("--anonymize", action="store_true",
                    help="生成匿名化副本（配合 --outdir），不动原仓库")
    ap.add_argument("--outdir", help="匿名化副本输出目录（必须是空目录或不存在）")
    args = ap.parse_args()

    if args.anonymize:
        return anonymize(args)

    env = load_env()
    env_map = {}
    skip_suffix = ("_USER", "_HOST", "_PORT", "_DN", "_NAME",
                   # 连接地址 / 模型名 / 桶名等：是配置，不是凭据
                   "_MODEL", "_URL", "_ENDPOINT", "_REGION", "_BUCKET", "_IMAGE", "_TAG",
                   "_VERSION", "_PATH", "_DIR", "_FILE", "_TIMEOUT", "_INTERVAL", "_LIMIT",
                   # K8s 对象名 / 拓扑位置：会大量出现在文档正文里，不是凭据
                   "_IP", "_NAMESPACE", "_NS", "_RELEASE", "_REALM", "_JOB", "_LABEL",
                   "_PROJECT", "_DOMAIN", "_CLUSTER", "_NODE", "_SERVICE", "_DEPLOYMENT",
                   # LDAP 目录结构（ou=people,dc=corp,dc=local）是组织结构，不是凭据
                   "_OU", "_BASE", "_FILTER",
                   # Sonar 项目 key（com.corp:maven-demo）/ LDAP DN 模板（uid={0},ou=...）
                   "_PROJECT_KEY", "_TEMPLATE")
    for k, v in env.items():
        # 主机/端口/用户名/DN 是连接信息，不是凭据，不做真值匹配
        if k.endswith(skip_suffix) or k.startswith("SSH_"):
            continue
        for var in variants(v):
            env_map.setdefault(var, k)

    counts = {"SECRET": 0, "INTERNAL": 0}
    samples = {"SECRET": [], "INTERNAL": []}
    by_file = {"SECRET": {}, "INTERNAL": {}}
    env_hits = []

    for fp in walk(args.targets or [ROOT]):
        rel = os.path.relpath(fp, ROOT).replace("\\", "/")
        if rel == ".env":
            continue
        try:
            with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                lines = f.readlines()
        except OSError:
            continue
        for i, line in enumerate(lines, 1):
            s = line.strip()
            if not s or (s.startswith("#") and "password" not in s.lower()):
                pass
            # 1) 已知真值（含编码/转义形态）
            for var in variants_map_hit(line, env_map):
                key = env_map[var]
                counts["SECRET"] += 1
                by_file["SECRET"][rel] = by_file["SECRET"].get(rel, 0) + 1
                samples["SECRET"].append("%s:%d  命中 .env 中的 %s（值已隐藏）" % (rel, i, key))
            # 2) 通用模式
            for label, rx in SECRET_PATTERNS:
                m = rx.search(line)
                if not m:
                    continue
                hit = m.group(0)
                if is_weak(hit, label, line):
                    continue
                counts["SECRET"] += 1
                by_file["SECRET"][rel] = by_file["SECRET"].get(rel, 0) + 1
                samples["SECRET"].append("%s:%d  %s: %s" % (rel, i, label, mask(hit)))
            if args.only == "secret":
                continue
            for label, rx in INTERNAL_PATTERNS:
                if rx.search(line):
                    counts["INTERNAL"] += 1
                    by_file["INTERNAL"][rel] = by_file["INTERNAL"].get(rel, 0) + 1
                    if len(samples["INTERNAL"]) < args.show * 3:
                        samples["INTERNAL"].append("%s:%d  %s  %s" % (rel, i, label, s[:90]))

    print("=== 凭据类（SECRET）===")
    if counts["SECRET"]:
        for s in (samples["SECRET"] if args.verbose else samples["SECRET"][: args.show]):
            print("  !", s)
        print("  共 %d 处，涉及 %d 个文件" % (counts["SECRET"], len(by_file["SECRET"])))
    else:
        print("  0 处 —— 仓库内没有 .env 真值或明文口令形态")

    if args.only != "secret":
        print("\n=== 内部信息（INTERNAL，不是口令，决定仓库是否设 Private）===")
        if counts["INTERNAL"]:
            for s in (samples["INTERNAL"] if args.verbose else samples["INTERNAL"][: args.show]):
                print("  -", s)
            print("  共 %d 处，涉及 %d 个文件（地址/域名占绝大多数，属有意保留的内部文档）"
                  % (counts["INTERNAL"], len(by_file["INTERNAL"])))
        else:
            print("  0 处")

    return 1 if counts["SECRET"] else 0


def variants_map_hit(line, env_map):
    found = []
    for var in env_map:
        if var in line:
            found.append(var)
    return found


# ---------- 匿名化（默认只写副本，原仓库一个字节都不动） ----------

COPY_SKIP_DIRS = {".git", "rendered", ".tmp", ".secrets", "__pycache__", "node_modules", ".venv", ".idea", ".vscode"}
COPY_SKIP_FILES = {".env"}
IP_RE = re.compile(r"\b(?:10|172|192)\.\d{1,3}\.\d{1,3}\.\d{1,3}\b")
# 假地址统一用 198.51.100.0/24（RFC 5737 文档专用段），避免和真实 10.x 撞车
FAKE_NET = "198.51.100."
DOMAIN_RE = re.compile(r"\b([a-z0-9-]+)\.corp\.local\b")

USER_MAP = {
    "dev01": "user01", "dev02": "user02", "dev03": "user03", "dev04": "user04",
    "dev05": "user05", "dev06": "user06", "ops01": "user07", "ops02": "user08",
    "qa01": "user09", "qa02": "user10", "lead01": "user11",
    "legacy1": "user12", "legacy2": "user13", "cli-test": "client-test",
}

ROBOT_RE = re.compile(r"robot\$[a-z0-9-]+\+")


def build_ip_map(texts):
    """稳定映射：同一个真实 IP 在任何文件里都换成同一个假 IP。"""
    ips = sorted({m.group(0) for t in texts for m in IP_RE.finditer(t)})
    # 常见地址优先给好记的假地址
    prefer = {"192.168.200.12": FAKE_NET + "10",
              "192.168.200.210": FAKE_NET + "100",
              "127.0.0.1": "127.0.0.1",
              "0.0.0.0": "0.0.0.0"}
    mapping = dict((k, v) for k, v in prefer.items() if k in ips)
    used = set(mapping.values())
    n = 1
    for ip in ips:
        if ip in mapping:
            continue
        while FAKE_NET + str(n) in used:
            n += 1
        mapping[ip] = FAKE_NET + str(n)
        used.add(mapping[ip])
    return mapping


def anonymize_text(text, ip_map):
    text = IP_RE.sub(lambda m: ip_map.get(m.group(0), m.group(0)), text)
    text = DOMAIN_RE.sub(lambda m: m.group(1) + ".example.com", text)
    text = text.replace("corp.local", "example.com")
    text = text.replace("dc=corp,dc=local", "dc=example,dc=org")
    text = text.replace("dc=corp,dc=org", "dc=example,dc=org")
    text = text.replace("realms/corp", "realms/example")
    text = text.replace("realm `corp`", "realm `example`")
    text = ROBOT_RE.sub("robot$", text)
    text = text.replace("robot$ci-builder", "robot$ci-builder")
    text = text.replace("robot$library+", "robot$")
    for real, fake in USER_MAP.items():
        text = re.sub(r"\b%s\b" % re.escape(real), fake, text)
    return text


def anonymize(args):
    if not args.outdir:
        print("[anonymize] 需要 --outdir，例如 --outdir ..\\cicd-public")
        return 2
    out = os.path.abspath(args.outdir)
    if os.path.exists(out) and os.listdir(out):
        print("[anonymize] 目标目录非空，先清空或换一个: %s" % out)
        return 2
    if os.path.abspath(out) == os.path.abspath(ROOT):
        print("[anonymize] 目标目录不能是原仓库")
        return 2

    files = [fp for fp in walk(args.targets or [ROOT])]
    texts, rels = [], []
    for fp in files:
        rel = os.path.relpath(fp, ROOT)
        if os.path.basename(fp) in COPY_SKIP_FILES or any(d in rel.split(os.sep) for d in COPY_SKIP_DIRS):
            continue
        try:
            with open(fp, "r", encoding="utf-8") as f:
                texts.append(f.read())
            rels.append(rel)
        except (UnicodeDecodeError, OSError):
            continue

    ip_map = build_ip_map(texts)
    total_subs = 0
    for rel, text in zip(rels, texts):
        new = anonymize_text(text, ip_map)
        if new != text:
            total_subs += 1
        dst = os.path.join(out, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with open(dst, "w", encoding="utf-8", newline="") as f:
            f.write(new)

    print("[anonymize] 副本目录: %s" % out)
    print("[anonymize] 复制文件 %d 个（跳过 .env/.git/rendered/__pycache__）" % len(rels))
    print("[anonymize] IP 映射 %d 条: %s" % (len(ip_map), ", ".join("%s→%s" % (k, v) for k, v in list(ip_map.items())[:6])))
    print("[anonymize] 域名: *.corp.local → *.example.com；robot$proj+ → robot$；账号 dev01.. → user01..；realm corp → example")
    print("[anonymize] 至少含一处替换的文件 %d 个" % total_subs)
    print("[anonymize] 下一步自检: python scripts/secrets/scan.py %s" % args.outdir)
    return 0


def is_weak(hit, label, ctx=""):
    if "<" in hit or "{" in hit or "%23" in hit:
        return True
    # URL / 基本认证里的口令段是 $PW、${PW}、$(...) 这类变量 → 运行时展开，不是明文
    if label in ("URL 带口令", "Basic Auth 明文") and cred_is_var(hit):
        return True
    # -u user:pass 这类手册通用示例
    if label == "Basic Auth 明文" and basic_auth_is_demo(hit):
        return True
    if any(h in hit for h in MASK_HINTS):
        return True
    # 关键字出现在无凭据语义的上下文中（--initial-cluster-token / csrf-token / tokenizer …）
    if any(w in (hit + " " + ctx).lower() for w in BENIGN_HIT_WORDS):
        return True
    if label == "赋值型口令":
        value = re.split(r"[:=]", hit, maxsplit=1)[-1].strip().strip('"').strip("'")
        if not value or len(value) < 6:
            return True
        if value.lower() in BENIGN_WORDS:
            return True
        # URL 模板（?token= / ?token=&limit=10）、中文说明、带括号/逗号的散文
        if re.search(r"[\u4e00-\u9fff&?()\[\]<>,\s]", value):
            return True
        if "=" in value or value.startswith("-"):
            return True
        if " " in value or value.count("/") == 1 and re.match(r"^[a-z0-9._/-]+$", value):
            return True   # "token verification failed"、Secret 资源名 argocd/gitlab-repo-creds
        if WEAK.match(value):
            return True
    return False


def mask(s):
    if len(s) <= 8:
        return "***"
    return s[:4] + "***" + s[-4:]


if __name__ == "__main__":
    sys.exit(main())
