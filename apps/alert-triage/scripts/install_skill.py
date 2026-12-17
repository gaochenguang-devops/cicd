#!/usr/bin/env python3
"""安装 / 更新 / 卸载 Skill（社区 SKILL.md 规范）。

装完自动调用 /api/skills/reload 热加载，不用重启服务。

用法：
  python scripts\\install_skill.py --list
  python scripts\\install_skill.py --from-git https://github.com/anthropics/skills --subpath pdf
  python scripts\\install_skill.py --from-git https://github.com/anthropics/skills --all
  python scripts\\install_skill.py --from-dir D:\\my-skill
  python scripts\\install_skill.py --from-zip D:\\a.zip --subpath docx
  python scripts\\install_skill.py --from-url https://raw.githubusercontent.com/.../SKILL.md --name my-skill
  python scripts\\install_skill.py --remove my-skill

常用参数：
  --tags istio,targetdown   注入 tags（写进 SKILL.md frontmatter），有 tags 才会被自动选中
  --force                   覆盖同名 skill
  --no-reload               装完不调用热加载接口
  --proxy URL               克隆用的 HTTP 代理，默认 http://127.0.0.1:7890
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

import httpx
import yaml

APP = Path(__file__).resolve().parent.parent
SKILLS = APP / "skills"
FM = re.compile(r"^---\s*\n(.*?)\n---\s*\n", re.S)
SERVICE = "http://127.0.0.1:8095"


def slug(name: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9\u4e00-\u9fff._-]+", "-", name.strip()).strip("-").lower()
    return s or "skill"


def read_meta(md: Path) -> dict:
    text = md.read_text(encoding="utf-8")
    m = FM.match(text)
    if not m:
        return {}
    try:
        return yaml.safe_load(m.group(1)) or {}
    except Exception:  # noqa: BLE001
        return {}


def write_tags(md: Path, tags: list[str]) -> None:
    """把 tags 写进 frontmatter，保留其余字段与正文。"""
    text = md.read_text(encoding="utf-8")
    m = FM.match(text)
    body = text[m.end():] if m else text
    meta = {}
    if m:
        try:
            meta = yaml.safe_load(m.group(1)) or {}
        except Exception:  # noqa: BLE001
            meta = {}
    meta["tags"] = sorted({str(t).strip() for t in tags if str(t).strip()})
    head = yaml.safe_dump(meta, allow_unicode=True, sort_keys=False).strip()
    md.write_text(f"---\n{head}\n---\n\n{body.lstrip()}", encoding="utf-8")


def validate(src: Path) -> dict:
    md = src / "SKILL.md"
    if not md.exists():
        raise SystemExit(f"[x] {src} 里没有 SKILL.md，不符合 skill 规范")
    meta = read_meta(md)
    if not meta.get("name") or not meta.get("description"):
        raise SystemExit(f"[x] {md} frontmatter 缺 name 或 description")
    return meta


def install(src: Path, tags: list[str], force: bool) -> tuple[str, str]:
    meta = validate(src)
    name = str(meta["name"])
    dst = SKILLS / slug(name)
    if dst.exists():
        if not force:
            print(f"  - 已存在，跳过：{name}（要覆盖加 --force）")
            return name, "skip"
        shutil.rmtree(dst)
        action = "updated"
    else:
        action = "installed"
    SKILLS.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src, dst, ignore=shutil.ignore_patterns(".git", "__pycache__", "*.pyc"))
    if tags:
        write_tags(dst / "SKILL.md", tags)
    print(f"  {'+' if action == 'installed' else '~'} {action}: {name} -> skills/{dst.name}")
    return name, action


def reload_service() -> None:
    try:
        r = httpx.post(f"{SERVICE}/api/skills/reload", timeout=15, trust_env=False)
        r.raise_for_status()
        d = r.json()
        print(f"[reload] 共 {d['count']} 个 skill；新增 {d['added'] or '无'}；移除 {d['removed'] or '无'}")
    except Exception as exc:  # noqa: BLE001
        print(f"[reload] 服务未响应（{exc.__class__.__name__}），装好的 skill 在下次启动时生效")


def git_clone(url: str, dest: Path, proxy: str) -> None:
    cmd = ["git"]
    if proxy:
        cmd += ["-c", f"http.proxy={proxy}", "-c", f"https.proxy={proxy}"]
    cmd += ["clone", "--depth", "1", "--quiet", url, str(dest)]
    print(f"[git] {url}")
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit(f"[x] 克隆失败：{(r.stderr or r.stdout).strip()[:400]}")


def main() -> int:
    ap = argparse.ArgumentParser(description="安装 / 更新 / 卸载 Skill")
    ap.add_argument("--list", action="store_true", help="列出已安装 skill")
    ap.add_argument("--from-git", help="Git 仓库地址（如 https://github.com/anthropics/skills）")
    ap.add_argument("--subpath", help="仓库内的 skill 子目录（可重复用逗号分隔）")
    ap.add_argument("--all", action="store_true", help="安装仓库内所有含 SKILL.md 的目录")
    ap.add_argument("--from-dir", help="本地 skill 目录（含 SKILL.md）")
    ap.add_argument("--from-zip", help="zip 包路径")
    ap.add_argument("--from-url", help="直接下载单个 SKILL.md")
    ap.add_argument("--name", help="配合 --from-url 指定 skill 目录名")
    ap.add_argument("--remove", help="卸载指定 skill（目录名）")
    ap.add_argument("--tags", default="", help="注入 tags，逗号分隔，例如 istio,targetdown")
    ap.add_argument("--force", action="store_true", help="覆盖同名 skill")
    ap.add_argument("--no-reload", action="store_true", help="不调用热加载")
    ap.add_argument("--proxy", default=os.environ.get("HTTPS_PROXY", "http://127.0.0.1:7890"))
    args = ap.parse_args()

    tags = [t for t in (args.tags or "").split(",") if t.strip()]

    if args.list or not any([args.from_git, args.from_dir, args.from_zip, args.from_url, args.remove]):
        if not SKILLS.exists():
            print("skills/ 不存在")
            return 0
        print(f"已安装 {len(list(SKILLS.glob('*/SKILL.md')))} 个 skill：")
        for md in sorted(SKILLS.glob("*/SKILL.md")):
            meta = read_meta(md)
            tags = meta.get("tags") or []
            tag_s = ",".join(str(t) for t in tags) or "（无 tags，不自动选中）"
            print(f"  - {md.parent.name:28s} tags={tag_s}")
            print(f"    {str(meta.get('description', ''))[:90]}")
        return 0

    if args.remove:
        dst = SKILLS / slug(args.remove)
        if not dst.exists():
            print(f"[x] 未找到 skills/{slug(args.remove)}")
            return 1
        shutil.rmtree(dst)
        print(f"[-] 已卸载：{dst.name}")
        if not args.no_reload:
            reload_service()
        return 0

    done = 0
    tmp_root = Path(tempfile.mkdtemp(prefix="skill-"))

    if args.from_git:
        repo = tmp_root / "repo"
        git_clone(args.from_git, repo, args.proxy)
        if args.all:
            targets = sorted({p.parent for p in repo.rglob("SKILL.md")})
        else:
            subs = [s.strip() for s in (args.subpath or "").split(",") if s.strip()]
            if not subs:
                targets = [repo] if (repo / "SKILL.md").exists() else []
                if not targets:
                    raise SystemExit("[x] 仓库根没有 SKILL.md，请用 --subpath 指定，或 --all")
            else:
                targets = [repo / s for s in subs]
        for t in targets:
            if not t.exists():
                print(f"  ! 子目录不存在：{t}")
                continue
            _, act = install(t, tags, args.force)
            done += act != "skip"

    elif args.from_dir:
        _, act = install(Path(args.from_dir), tags, args.force)
        done += act != "skip"

    elif args.from_zip:
        zdir = tmp_root / "zip"
        with zipfile.ZipFile(args.from_zip) as z:
            z.extractall(zdir)
        sub = args.subpath
        base = zdir / sub if sub else zdir
        if not (base / "SKILL.md").exists():
            cands = sorted({p.parent for p in zdir.rglob("SKILL.md")})
            if len(cands) == 1:
                base = cands[0]
            elif not cands:
                raise SystemExit("[x] zip 内没有 SKILL.md")
            else:
                print("zip 内有多个 skill，请用 --subpath 指定：" + ", ".join(c.name for c in cands))
                return 1
        _, act = install(base, tags, args.force)
        done += act != "skip"

    elif args.from_url:
        name = args.name or Path(args.from_url).parent.name or "from-url"
        d = tmp_root / "url" / slug(name)
        d.mkdir(parents=True, exist_ok=True)
        r = httpx.get(args.from_url, timeout=30, follow_redirects=True, trust_env=True)
        r.raise_for_status()
        (d / "SKILL.md").write_text(r.text, encoding="utf-8")
        _, act = install(d, tags, args.force)
        done += act != "skip"

    shutil.rmtree(tmp_root, ignore_errors=True)
    print(f"\n完成：{done} 个 skill 变更")
    if not args.no_reload:
        reload_service()
    return 0


if __name__ == "__main__":
    sys.exit(main())
