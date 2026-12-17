"""OpenAI 兼容大模型客户端 + 结构化解析 + 工具调用（Skill 注册）一轮补充取证。"""
from __future__ import annotations

import json
import re
import time
from typing import Any

import httpx

from app.config import Settings
from app.llm.prompts import SYSTEM_PROMPT, tool_result_prompt
from app.models import LLMVerdict, RiskLevel

_FENCE = re.compile(r"^```(?:json)?|```$", re.M)
_TRAILING_COMMA = re.compile(r",\s*([}\]])")


class LlmError(RuntimeError):
    pass


def parse_json_object(text: str) -> dict[str, Any]:
    """尽量从模型输出里抠出一个 JSON 对象，失败返回空 dict。"""
    if not text:
        return {}
    cleaned = _FENCE.sub("", text).strip()
    start, end = cleaned.find("{"), cleaned.rfind("}")
    if start >= 0 and end > start:
        cleaned = cleaned[start : end + 1]
    for candidate in (cleaned, _TRAILING_COMMA.sub(r"\1", cleaned)):
        try:
            obj = json.loads(candidate)
            return obj if isinstance(obj, dict) else {}
        except Exception:  # noqa: BLE001
            continue
    return {}


def to_verdict(payload: dict[str, Any], model: str, latency_ms: int, min_conf: float) -> LLMVerdict:
    if not payload:
        return LLMVerdict(model=model, latency_ms=latency_ms, confidence=0.0, error="模型未返回可解析的 JSON")
    try:
        conf = float(payload.get("confidence", 0))
    except Exception:  # noqa: BLE001
        conf = 0.0
    conf = max(0.0, min(1.0, conf))
    risk_raw = str(payload.get("risk", "P2")).upper().strip()
    risk = RiskLevel(risk_raw) if risk_raw in ("P1", "P2", "P3") else RiskLevel.P2
    verdict = LLMVerdict(
        summary=str(payload.get("summary", ""))[:200],
        root_cause=str(payload.get("root_cause", ""))[:400],
        risk=risk,
        confidence=conf,
        actions=[str(a)[:200] for a in (payload.get("actions") or [])][:5],
        evidence=[str(e)[:200] for e in (payload.get("evidence") or [])][:6],
        suppress=bool(payload.get("suppress", False)),
        suppress_reason=str(payload.get("suppress_reason", ""))[:200],
        category=str(payload.get("category", ""))[:60],
        model=model,
        latency_ms=latency_ms,
        accepted=conf >= min_conf,
    )
    if verdict.suppress and not verdict.suppress_reason:
        verdict.suppress = False          # 没有理由的抑制一律不采信
    return verdict


class LlmClient:
    def __init__(self, cfg: Settings, toolbox=None):
        self.cfg = cfg
        self.tb = toolbox

    async def _post(self, client: httpx.AsyncClient, body: dict[str, Any]) -> dict[str, Any]:
        resp = await client.post("/chat/completions", json=body)
        if resp.status_code != 200:
            raise LlmError(f"LLM {resp.status_code}: {resp.text[:240]}")
        data = resp.json()
        choices = data.get("choices") or []
        if not choices:
            raise LlmError("LLM 返回为空")
        return choices[0].get("message", {})

    async def probe(self) -> bool:
        """轻量探活：只列模型，不做推理，避免健康检查被模型冷启动拖死。"""
        headers = {"Authorization": f"Bearer {self.cfg.llm_api_key}"}
        try:
            async with httpx.AsyncClient(base_url=self.cfg.llm_base_url, timeout=3.0, headers=headers) as client:
                resp = await client.get("/models")
            return resp.status_code == 200
        except Exception:  # noqa: BLE001
            return False

    async def chat(self, messages: list[dict[str, Any]], tools: list[dict] | None = None) -> dict[str, Any]:
        body: dict[str, Any] = {
            "model": self.cfg.llm_model,
            "messages": messages,
            "temperature": self.cfg.llm_temperature,
            "max_tokens": self.cfg.llm_max_tokens,
            "stream": False,
        }
        if tools:
            body["tools"] = tools
            body["tool_choice"] = "auto"
        headers = {"Authorization": f"Bearer {self.cfg.llm_api_key}"}
        async with httpx.AsyncClient(base_url=self.cfg.llm_base_url, timeout=self.cfg.llm_timeout, headers=headers) as client:
            return await self._post(client, body)

    async def analyze(self, user_prompt: str, allow_tools: bool = True) -> LLMVerdict:
        """一次研判。失败不抛异常，返回带 error 的空结论，由上层降级到规则结论。"""
        started = time.time()
        messages: list[dict[str, Any]] = [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": user_prompt},
        ]
        try:
            msg = await self.chat(messages, tools=self.tb.schemas() if (allow_tools and self.tb) else None)
            tool_calls = msg.get("tool_calls") or []
            if tool_calls and self.tb:
                messages.append(
                    {"role": "assistant", "content": msg.get("content") or "", "tool_calls": tool_calls}
                )
                for call in tool_calls[:3]:
                    fn = call.get("function", {})
                    name = fn.get("name", "")
                    try:
                        args = json.loads(fn.get("arguments") or "{}")
                    except Exception:  # noqa: BLE001
                        args = {}
                    try:
                        result = await self.tb.execute(name, args, approved=False)
                    except Exception as exc:  # noqa: BLE001
                        result = {"error": str(exc)}
                    messages.append({"role": "tool", "tool_call_id": call.get("id", ""), "content": json.dumps(result, ensure_ascii=False, default=str)[:4000]})
                messages.append(
                    {
                        "role": "user",
                        "content": "补充取证已完成。现在只输出最终 JSON 对象（字段见 system schema），不要 markdown。",
                    }
                )
                msg = await self.chat(messages)
            latency = int((time.time() - started) * 1000)
            return to_verdict(parse_json_object(msg.get("content") or ""), self.cfg.llm_model, latency, self.cfg.llm_min_confidence)
        except Exception as exc:  # noqa: BLE001
            latency = int((time.time() - started) * 1000)
            return LLMVerdict(model=self.cfg.llm_model, latency_ms=latency, confidence=0.0, error=str(exc)[:240])

    async def embed(self, texts: list[str]) -> list[list[float]]:
        """用 Ollama 原生 /api/embed 做向量；失败抛 LlmError 由 RAG 降级到关键词检索。"""
        base = self.cfg.llm_base_url.rstrip("/")
        if base.endswith("/v1"):
            base = base[: -len("/v1")]
        try:
            async with httpx.AsyncClient(base_url=base, timeout=20.0) as client:
                resp = await client.post("/api/embed", json={"model": self.cfg.embed_model, "input": texts})
            if resp.status_code != 200:
                raise LlmError(f"embed {resp.status_code}")
            return resp.json().get("embeddings", [])
        except Exception as exc:  # noqa: BLE001
            raise LlmError(str(exc)) from exc
