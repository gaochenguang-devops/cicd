"""运维 RAG 知识库。

- 语料：knowledge/**/*.md，按二级标题切片（一段 = 一个可独立引用的处置知识）。
- 检索：优先向量（Ollama /api/embed + bge-m3），失败自动降级为 BM25-lite 关键词检索，
  保证模型服务异常时 RAG 不整体不可用。
- 切片带 source（相对路径 + 标题），便于在研判结果里溯源。
"""
from __future__ import annotations

import hashlib
import json
import math
import re
from collections import Counter
from pathlib import Path
from typing import Any

from app.config import APP_DIR, Settings
from app.llm.client import LlmClient, LlmError

_TOKEN = re.compile(r"[a-z0-9_.\-]{2,}|[\u4e00-\u9fff]{2}")


def tokenize(text: str) -> list[str]:
    text = text.lower()
    words = _TOKEN.findall(text)
    # 中文再补 2-gram，避免整词切不开
    grams = [text[i : i + 2] for i in range(len(text) - 1) if "\u4e00" <= text[i] <= "\u9fff" and "\u4e00" <= text[i + 1] <= "\u9fff"]
    return words + grams


class KnowledgeBase:
    def __init__(self, cfg: Settings, llm: LlmClient | None = None):
        self.cfg = cfg
        self.llm = llm
        self.chunks: list[dict[str, Any]] = []
        self.vectors: list[list[float]] | None = None
        self._df: Counter = Counter()
        self._avg_len: float = 0.0

    # ---------------- 装载 ----------------
    def load(self) -> int:
        root = Path(self.cfg.knowledge_dir)
        chunks: list[dict[str, Any]] = []
        if root.exists():
            for path in sorted(root.rglob("*.md")):
                text = path.read_text(encoding="utf-8")
                rel = str(path.relative_to(root)).replace("\\", "/")
                for block in re.split(r"\n(?=## )", text):
                    block = block.strip()
                    if len(block) < 40:
                        continue
                    title = block.splitlines()[0].lstrip("# ").strip()
                    chunks.append({"source": f"{rel}#{title}", "title": title, "text": block[:1500]})
        self.chunks = chunks
        self._build_bm25()
        return len(chunks)

    def _build_bm25(self) -> None:
        self._df = Counter()
        lengths = []
        for c in self.chunks:
            toks = set(tokenize(c["text"]))
            lengths.append(len(tokenize(c["text"])))
            for t in toks:
                self._df[t] += 1
        self._avg_len = sum(lengths) / max(len(lengths), 1)

    async def build_vectors(self) -> bool:
        if not self.llm or not self.chunks:
            return False
        cache = APP_DIR / "data" / "kb_index.json"
        digest = hashlib.sha1("".join(c["text"] for c in self.chunks).encode()).hexdigest()
        if cache.exists():
            try:
                saved = json.loads(cache.read_text(encoding="utf-8"))
                if saved.get("digest") == digest and len(saved.get("vectors", [])) == len(self.chunks):
                    self.vectors = saved["vectors"]
                    return True
            except Exception:  # noqa: BLE001
                pass
        try:
            vecs: list[list[float]] = []
            for i in range(0, len(self.chunks), 8):
                batch = [c["text"] for c in self.chunks[i : i + 8]]
                vecs.extend(await self.llm.embed(batch))
            if len(vecs) != len(self.chunks):
                return False
            self.vectors = vecs
            cache.parent.mkdir(parents=True, exist_ok=True)
            cache.write_text(json.dumps({"digest": digest, "vectors": vecs}), encoding="utf-8")
            return True
        except LlmError:
            self.vectors = None
            return False

    # ---------------- 检索 ----------------
    def _bm25(self, query: str, k: int) -> list[dict[str, Any]]:
        q_tokens = tokenize(query)
        if not q_tokens or not self.chunks:
            return []
        n = len(self.chunks)
        scored = []
        for c in self.chunks:
            toks = tokenize(c["text"])
            tf = Counter(toks)
            score = 0.0
            for q in set(q_tokens):
                if q not in tf:
                    continue
                idf = math.log(1 + (n - self._df[q] + 0.5) / (self._df[q] + 0.5))
                denom = tf[q] + 1.2 * (1 - 0.75 + 0.75 * len(toks) / max(self._avg_len, 1))
                score += idf * tf[q] * 2.2 / denom
            if score > 0:
                scored.append((score, c))
        scored.sort(key=lambda x: x[0], reverse=True)
        top = scored[:k]
        mx = top[0][0] if top else 1.0
        return [{"source": c["source"], "text": c["text"], "score": round(s / mx, 3)} for s, c in top]

    def _vector(self, query_vec: list[float], k: int) -> list[dict[str, Any]]:
        def cos(a: list[float], b: list[float]) -> float:
            num = sum(x * y for x, y in zip(a, b))
            da = math.sqrt(sum(x * x for x in a)) or 1e-9
            db = math.sqrt(sum(y * y for y in b)) or 1e-9
            return num / (da * db)

        scored = [(cos(query_vec, v), c) for v, c in zip(self.vectors or [], self.chunks)]
        scored.sort(key=lambda x: x[0], reverse=True)
        return [{"source": c["source"], "text": c["text"], "score": round(s, 3)} for s, c in scored[:k]]

    async def search(self, query: str, k: int | None = None) -> list[dict[str, Any]]:
        k = k or self.cfg.rag_top_k
        if not self.chunks:
            return []
        if self.vectors and self.llm:
            try:
                qv = (await self.llm.embed([query]))[0]
                vec_hits = self._vector(qv, k)
                kw_hits = self._bm25(query, k)
                merged: dict[str, dict[str, Any]] = {}
                for hit in vec_hits:
                    merged[hit["source"]] = {**hit, "score": hit["score"] * 0.7}
                for hit in kw_hits:
                    if hit["source"] in merged:
                        merged[hit["source"]]["score"] = round(merged[hit["source"]]["score"] + hit["score"] * 0.3, 3)
                    else:
                        merged[hit["source"]] = {**hit, "score": round(hit["score"] * 0.3, 3)}
                return sorted(merged.values(), key=lambda x: x["score"], reverse=True)[:k]
            except Exception:  # noqa: BLE001
                pass
        return self._bm25(query, k)
