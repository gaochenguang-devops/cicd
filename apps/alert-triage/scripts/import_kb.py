#!/usr/bin/env python3
"""把运维资料导入知识库（knowledge/），并热加载。

切片规则（服务侧一致）：按 `## ` 二级标题切，每节 ≥40 字符算一条知识。
所以「导入文档里用 ## 分节」= 「每条处置知识一片」，检索命中率最高。

用法：
  python scripts\\import_kb.py --text "现象：TargetDown :15020 ..." --title istio-15020
  python scripts\\import_kb.py --file D:\\runbook.md --title 磁盘告警处置
  python scripts\\import_kb.py --dir D:\\kb\\           # 递归导入 md / txt
  python scripts\\import_kb.py --url https://example.com/post-mortem   # 抓网页正文
  python scripts\\import_kb.py --list
  python scripts\\import_kb.py --file x.md --no-reload
"""
from __future__ import annotations

import argparse
import hashlib
import re
import sys
from datetime import datetime
from pathlib import Path

import httpx

APP = Path(__file__).resolve().parent.parent
KB = APP / "knowledge"
IMPORTED = KB / "imported"
SERVICE = "http://127.0.0.1:8095"
TEXT_EXT = {".md", ".markdown", ".txt"}


def slug(text: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9\u4e00-\u9fff]+", "-", text.strip()).strip("-").lower()
    return (s or "kb")[:48]


def html_to_text(html: str) -> str:
    html = re.sub(r"(?is)<(script|style|noscript).*?</\1>", " ", html)
    html = re.sub(r"(?i)</(p|div|li|h[1-6]|tr|section|article)>", "\n", html)
    html = re.sub(r"(?i)<br\s*/?>", "\n", html)
    text = re.sub(r"(?s)<[^>]+>", " ", html)
    text = (
        text.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">")
        .replace("&amp;", "&").replace("&quot;", '"').replace("&#39;", "'")
    )
    lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in text.splitlines()]
    return "\n".join(ln for ln in lines if ln)


def normalize(body: str, title: str) -> str:
    body = body.replace("\r\n", "\n").strip()
    # 去掉重复的首行标题，统一由我们自己加
    lines = body.splitlines()
    while lines and (lines[0].startswith("# ") or not lines[0].strip()):
        lines.pop(0)
    body = "\n".join(lines).strip()
    if not re.search(r"(?m)^##\s+", body):
        body = f"## {title}\n\n{body}"
    return body


def count_chunks(text: str) -> int:
    n = 0
    for block in re.split(r"\n(?=## )", text):
        if len(block.strip()) >= 40:
            n += 1
    return n


def save(body: str, title: str, source: str, force: bool = False) -> Path | None:
    IMPORTED.mkdir(parents=True, exist_ok=True)
    norm = normalize(body, title)
    digest = hashlib.sha1(norm.encode("utf-8")).hexdigest()[:8]
    path = IMPORTED / f"{datetime.now():%Y%m%d}-{slug(title)}-{digest}.md"
    if path.exists() and not force:
        print(f"  = 已存在，跳过：{path.name}")
        return None
    # 来源信息放末尾注释：不吃掉第一条切片，也不进模型上下文正文
    tail = f"\n\n<!-- source: {source} | imported: {datetime.now():%Y-%m-%d %H:%M} -->\n"
    text = norm + tail
    path.write_text(text, encoding="utf-8")
    print(f"  + {path.relative_to(APP)}  切片 {count_chunks(text)} 条")
    return path


def reload_service() -> None:
    try:
        r = httpx.post(f"{SERVICE}/api/knowledge/reload", timeout=300, trust_env=False)
        r.raise_for_status()
        d = r.json()
        print(f"[reload] 切片 {d['chunks']} 条，向量索引 {'启用' if d['vectors'] else '未启用（关键词检索）'}")
    except Exception as exc:  # noqa: BLE001
        print(f"[reload] 服务未响应（{exc.__class__.__name__}），下次启动时生效")


def main() -> int:
    ap = argparse.ArgumentParser(description="导入运维资料到知识库")
    ap.add_argument("--file", help="单个 md/txt")
    ap.add_argument("--dir", help="目录（递归导入 md/txt）")
    ap.add_argument("--url", help="网页地址，抓正文")
    ap.add_argument("--text", help="直接给一段文本")
    ap.add_argument("--title", help="知识标题（切片命名用）")
    ap.add_argument("--list", action="store_true", help="列出已导入文件")
    ap.add_argument("--no-reload", action="store_true", help="导入后不调热加载")
    ap.add_argument("--force", action="store_true", help="内容相同也重新写入")
    args = ap.parse_args()

    if args.list or not any([args.file, args.dir, args.url, args.text]):
        files = sorted(IMPORTED.glob("*.md")) if IMPORTED.exists() else []
        builtin = sorted(p for p in KB.glob("*.md"))
        print(f"内置知识：{len(builtin)} 个文件")
        for p in builtin:
            print(f"  - {p.name}  切片 {count_chunks(p.read_text(encoding='utf-8'))} 条")
        print(f"导入知识：{len(files)} 个文件")
        for p in files:
            print(f"  - {p.name}  切片 {count_chunks(p.read_text(encoding='utf-8'))} 条")
        return 0

    saved = 0
    if args.text:
        title = args.title or "手工录入"
        saved += bool(save(args.text, title, "手工录入", args.force))

    if args.file:
        p = Path(args.file)
        if not p.exists():
            print(f"[x] 文件不存在：{p}")
            return 1
        title = args.title or p.stem
        saved += bool(save(p.read_text(encoding="utf-8", errors="ignore"), title, f"file:{p.name}", args.force))

    if args.dir:
        for p in sorted(Path(args.dir).rglob("*")):
            if p.is_file() and p.suffix.lower() in TEXT_EXT:
                saved += bool(save(p.read_text(encoding="utf-8", errors="ignore"), p.stem, f"dir:{p.name}", args.force))

    if args.url:
        r = httpx.get(args.url, timeout=30, follow_redirects=True, trust_env=True)
        r.raise_for_status()
        title = args.title or (Path(r.url.path).stem or "网页导入")
        body = html_to_text(r.text)
        if len(body) < 80:
            print("[x] 抓到的正文太短，可能是动态渲染页面，建议手工复制成 md 再 --file 导入")
            return 1
        saved += bool(save(body, title, f"url:{r.url}", args.force))

    print(f"\n新增 {saved} 个知识文件")
    if saved and not args.no_reload:
        reload_service()
    return 0


if __name__ == "__main__":
    sys.exit(main())
