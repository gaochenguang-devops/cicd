"""Skill 加载器：遵循社区 SKILL.md 规范（YAML frontmatter + 渐进披露）。

目录约定：
    skills/<skill-name>/SKILL.md          # 必需：name/description + 正文
    skills/<skill-name>/references/*.md   # 可选：细节资料，按需读取（渐进披露第二层）
    skills/<skill-name>/scripts/          # 可选：可执行脚本

渐进披露：
1. 常驻上下文只放 name + description（很省 token）；
2. 命中某个告警时，才把该 Skill 的正文注入 prompt；
3. references 只有正文里明确要求时才读。
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

from app.models import Alert, RuleVerdict

_FRONTMATTER = re.compile(r"^---\s*\n(.*?)\n---\s*\n", re.S)


@dataclass
class Skill:
    name: str
    description: str
    path: Path
    version: str = "1.0.0"
    tags: list[str] = field(default_factory=list)
    tools: list[str] = field(default_factory=list)
    body: str = ""
    references: list[str] = field(default_factory=list)
    scripts: list[str] = field(default_factory=list)

    def meta(self) -> dict[str, Any]:
        return {
            "name": self.name,
            "description": self.description,
            "version": self.version,
            "tags": self.tags,
            "tools": self.tools,
            "references": self.references,
            "scripts": self.scripts,
        }


class SkillRegistry:
    def __init__(self, cfg):
        self.cfg = cfg
        self.skills: dict[str, Skill] = {}

    def load(self) -> int:
        root = Path(self.cfg.skills_dir)
        self.skills.clear()
        if not root.exists():
            return 0
        for md in sorted(root.glob("*/SKILL.md")):
            skill = self._parse(md)
            if skill:
                self.skills[skill.name] = skill
        return len(self.skills)

    def _parse(self, md: Path) -> Skill | None:
        text = md.read_text(encoding="utf-8")
        meta: dict[str, Any] = {}
        body = text
        m = _FRONTMATTER.match(text)
        if m:
            try:
                meta = yaml.safe_load(m.group(1)) or {}
            except Exception:  # noqa: BLE001
                meta = {}
            body = text[m.end():]
        name = str(meta.get("name") or md.parent.name)
        if not meta.get("description"):
            return None
        base = md.parent
        return Skill(
            name=name,
            description=str(meta.get("description")),
            path=md,
            version=str(meta.get("version", "1.0.0")),
            tags=[str(t) for t in (meta.get("tags") or [])],
            tools=[str(t) for t in (meta.get("tools") or [])],
            body=body.strip(),
            references=[str(p.relative_to(base)).replace("\\", "/") for p in sorted((base / "references").glob("**/*")) if p.is_file()] if (base / "references").exists() else [],
            scripts=[str(p.relative_to(base)).replace("\\", "/") for p in sorted((base / "scripts").glob("**/*")) if p.is_file()] if (base / "scripts").exists() else [],
        )

    def list(self) -> list[dict[str, Any]]:
        """第一层：只给 name + description。"""
        return [{"name": s.name, "description": s.description, "tags": s.tags} for s in self.skills.values()]

    def get(self, name: str) -> Skill | None:
        return self.skills.get(name)

    def read_reference(self, skill: str, ref: str) -> str:
        sk = self.skills.get(skill)
        if not sk:
            raise KeyError(f"未知 skill: {skill}")
        path = (sk.path.parent / ref).resolve()
        if not str(path).startswith(str(sk.path.parent.resolve())):
            raise PermissionError("reference 路径越界")
        return path.read_text(encoding="utf-8")

    def select(self, alert: Alert, rule: RuleVerdict) -> Skill | None:
        """按标签/类别/告警名给 skill 打分，取最高分；0 分不注入。"""
        hay = " ".join([alert.alertname, rule.category, alert.namespace, alert.labels.get("job", "")]).lower()
        best, best_score = None, 0
        for s in self.skills.values():
            score = 0
            for tag in s.tags:
                if tag.lower() and tag.lower() in hay:
                    score += 3
            for kw in s.description.lower().split():
                if len(kw) > 3 and kw in hay:
                    score += 1
            if score > best_score:
                best, best_score = s, score
        return best
