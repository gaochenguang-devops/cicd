"""FastAPI 装配层：路由 + 生命周期 + 自监控。

启动顺序：配置 → 日志 → SQLite → Redis(容错包装) → 工具 → 规则 → 知识库 → Skill → LLM → 通知 → Pipeline
关键原则：任何外部依赖初始化失败都不能阻止服务启动（告警链路优先）。
"""
from __future__ import annotations

import asyncio
import json
import time
import uuid
from contextlib import asynccontextmanager
from typing import Any

from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.responses import PlainTextResponse

from app.config import APP_DIR, Settings, get_settings
from app.context.tools import ContextCollector, ToolBox, ToolError
from app.core.pipeline import P3Aggregator, TriagePipeline
from app.core.rules import RuleEngine
from app.core.safe_state import SafeState
from app.core.state import StateStore
from app.llm.client import LlmClient
from app.log import logger, setup
from app.models import AMWebhook, Alert, ApprovalIn, FeedbackIn, TriageResult, iso
from app.notify.dingtalk import DingTalkNotifier
from app.rag.knowledge import KnowledgeBase
from app.skills.loader import SkillRegistry
from app.storage.db import Store

STATE: dict[str, Any] = {}


@asynccontextmanager
async def lifespan(app: FastAPI):
    cfg: Settings = get_settings()
    setup(cfg.log_level)
    logger.info("启动告警研判服务 model={} prom={} redis={}:{}", cfg.llm_model, cfg.prom_url, cfg.redis_host, cfg.redis_port)

    store = Store(cfg.db_path)
    raw_state = StateStore(cfg)
    state = SafeState(raw_state)
    tb = ToolBox(cfg)
    collector = ContextCollector(cfg, tb)
    engine = RuleEngine()
    kb = KnowledgeBase(cfg, LlmClient(cfg, tb))
    skills = SkillRegistry(cfg)
    llm = LlmClient(cfg, tb)
    notifier = DingTalkNotifier(cfg)

    n_kb = kb.load()
    n_skill = skills.load()
    logger.info("知识库切片 {} 条，Skill {} 个，工具 {} 个", n_kb, n_skill, len(tb.specs))

    pipeline = TriagePipeline(cfg, state, store, engine, collector, kb, skills, llm, notifier)
    aggregator = P3Aggregator(pipeline, cfg.aggregate_window)
    aggregator.start()

    async def warm_vectors():
        # 延后执行：避免启动瞬间和 Ollama 抢模型，把首轮健康检查拖住
        await asyncio.sleep(20)
        try:
            ok = await kb.build_vectors()
        except Exception:  # noqa: BLE001
            ok = False
        logger.info("RAG 向量索引: {}", "启用" if ok else "未启用（降级为关键词检索）")

    warmer = asyncio.create_task(warm_vectors())

    STATE.update(
        {
            "cfg": cfg, "store": store, "state": state, "raw_state": raw_state,
            "toolbox": tb, "collector": collector, "engine": engine,
            "kb": kb, "skills": skills, "llm": llm, "notifier": notifier,
            "pipeline": pipeline, "started_at": time.time(),
        }
    )
    try:
        yield
    finally:
        warmer.cancel()
        await aggregator.stop()
        await raw_state.close()


app = FastAPI(title="Alert Triage Service", version="2.0.0", lifespan=lifespan)


# ---------------- 鉴权（可选） ----------------
async def auth(cfg: Settings = Depends(get_settings), authorization: str = Header(default="")) -> None:
    if not cfg.api_token:
        return
    if authorization != f"Bearer {cfg.api_token}":
        raise HTTPException(401, "无效 token")


# ---------------- 健康与自监控 ----------------
@app.get("/healthz")
async def healthz():
    cfg: Settings = STATE.get("cfg") or get_settings()
    redis_ok = False
    llm_ok = False
    if "state" in STATE:
        try:
            redis_ok = await asyncio.wait_for(STATE["state"].ping(), timeout=2.5)
        except Exception:  # noqa: BLE001
            redis_ok = False
    if "llm" in STATE:
        try:
            llm_ok = await asyncio.wait_for(STATE["llm"].probe(), timeout=2.0)
        except Exception:  # noqa: BLE001
            llm_ok = False
    body = {
        "status": "ok",
        "redis": redis_ok,
        "llm": llm_ok,
        "llm_model": cfg.llm_model,
        "skills": len(STATE["skills"].skills) if "skills" in STATE else 0,
        "knowledge_chunks": len(STATE["kb"].chunks) if "kb" in STATE else 0,
        "tools": len(STATE["toolbox"].specs) if "toolbox" in STATE else 0,
        "uptime_sec": int(time.time() - STATE.get("started_at", time.time())),
    }
    if not (redis_ok and llm_ok):
        body["status"] = "degraded"
    return body


@app.get("/metrics", response_class=PlainTextResponse)
async def metrics():
    stats = await STATE["state"].stats() if "state" in STATE else {}
    lines = ["# HELP triage_alert_total 告警处理计数", "# TYPE triage_alert_total counter"]
    for k, v in sorted(stats.items()):
        lines.append(f'triage_alert_total{{stage="{k}"}} {v}')
    if "store" in STATE:
        fb = STATE["store"].feedback_stats()
        lines.append(f'triage_feedback_accuracy {fb["accuracy"] if fb["accuracy"] is not None else 0}')
    return "\n".join(lines) + "\n"


# ---------------- Alertmanager webhook ----------------
@app.post("/webhook/alertmanager", status_code=202)
async def webhook_alertmanager(payload: AMWebhook, _: None = Depends(auth)):
    logger.info("收到告警组 group={} alerts={} status={}", payload.groupKey, len(payload.alerts), payload.status)
    try:
        results = await STATE["pipeline"].handle_webhook(payload)
    except Exception as exc:  # noqa: BLE001
        logger.exception("处理告警组失败: {}", exc)
        raise HTTPException(500, f"处理失败: {exc}") from exc
    return {"accepted": len(results), "results": [r.brief() for r in results]}


@app.post("/api/triage", response_model=TriageResult)
async def triage_one(alert: Alert, _: None = Depends(auth)):
    return await STATE["pipeline"].process(alert)


# ---------------- 查询 ----------------
@app.get("/api/alerts")
async def list_alerts(
    limit: int = 50, risk: str = "", namespace: str = "", noise: str = "", _: None = Depends(auth)
):
    return {"items": STATE["store"].list(limit=limit, risk=risk, namespace=namespace, noise=noise)}


@app.get("/api/alerts/{fp}")
async def get_alert(fp: str, _: None = Depends(auth)):
    row = STATE["store"].get(fp)
    if not row:
        raise HTTPException(404, "未找到该 fingerprint")
    row["events"] = STATE["store"].events(fp)
    return row


@app.get("/api/recent")
async def recent(limit: int = 20, _: None = Depends(auth)):
    return {"items": await STATE["state"].recent(limit)}


@app.get("/api/stats")
async def stats(_: None = Depends(auth)):
    return {
        "redis": await STATE["state"].stats(),
        "feedback": STATE["store"].feedback_stats(),
        "skills": STATE["skills"].list(),
        "tools": STATE["toolbox"].describe(),
        "knowledge_chunks": len(STATE["kb"].chunks),
        "vector_index": bool(STATE["kb"].vectors),
    }


# ---------------- Skill / Tool ----------------
@app.get("/api/skills")
async def list_skills(_: None = Depends(auth)):
    return {"items": STATE["skills"].list()}


@app.get("/api/skills/{name}")
async def get_skill(name: str, _: None = Depends(auth)):
    sk = STATE["skills"].get(name)
    if not sk:
        raise HTTPException(404, "未找到 skill")
    return {**sk.meta(), "body": sk.body}


@app.get("/api/tools")
async def list_tools(_: None = Depends(auth)):
    return {"items": STATE["toolbox"].describe()}


@app.post("/api/skills/reload")
async def reload_skills(refresh_vectors: bool = False, _: None = Depends(auth)):
    """热加载 skills/：装完新 skill 不用重启服务。"""
    diff = STATE["skills"].reload()
    logger.info("Skill 热加载：共 {} 个，新增 {}，移除 {}", diff["count"], diff["added"], diff["removed"])
    return diff


@app.post("/api/knowledge/reload")
async def reload_knowledge(refresh_vectors: bool = True, _: None = Depends(auth)):
    """热加载 knowledge/：导入新文档后重建切片（可选重建向量索引）。"""
    kb = STATE["kb"]
    n = kb.load()
    ok = False
    if refresh_vectors:
        try:
            ok = await asyncio.wait_for(kb.build_vectors(), timeout=180)
        except Exception as exc:  # noqa: BLE001
            logger.warning("知识库向量重建失败，降级关键词检索: {}", exc)
    logger.info("知识库热加载：{} 条切片，向量 {}", n, "启用" if ok else "未启用")
    return {"chunks": n, "vectors": ok, "bm25_terms": len(kb._df)}


@app.post("/api/tools/{name}")
async def call_tool(name: str, body: dict[str, Any], approval: str = "", _: None = Depends(auth)):
    spec = STATE["toolbox"].specs.get(name)
    if not spec:
        raise HTTPException(404, "未知工具")
    approved = False
    if spec.requires_approval:
        if not approval:
            raise HTTPException(403, "高危工具需先申请审批，并用 approval=<id> 调用")
        rec = await STATE["state"].consume_approval(approval)
        if not rec or rec.get("tool") != name:
            raise HTTPException(403, "审批无效或已使用")
        approved = True
    try:
        result = await STATE["toolbox"].execute(name, body, approved=approved)
    except ToolError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"tool": name, "result": result}


# ---------------- 高危动作审批 ----------------
@app.post("/api/approvals")
async def create_approval(body: ApprovalIn, _: None = Depends(auth)):
    aid = uuid.uuid4().hex[:12]
    await STATE["state"].create_approval(
        aid, {"tool": body.tool, "args": body.args, "reason": body.reason, "created_at": iso()}
    )
    return {"approval_id": aid, "tool": body.tool, "note": "需人工在钉钉/值班确认后，用该 id 调用 /api/tools/{tool}?approval=<id>"}


@app.get("/api/approvals/{aid}")
async def read_approval(aid: str, _: None = Depends(auth)):
    rec = await STATE["raw_state"].get_approval(aid)
    if not rec:
        raise HTTPException(404, "审批不存在或已过期")
    return rec


# ---------------- 反馈闭环 ----------------
@app.post("/api/feedback")
async def feedback(fb: FeedbackIn, _: None = Depends(auth)):
    STATE["store"].save_feedback(fb, iso())
    logger.info("收到反馈 fp={} correct={} note={}", fb.fingerprint, fb.correct, fb.note[:60])
    return {"ok": True, "stats": STATE["store"].feedback_stats()}


@app.get("/api/feedback/stats")
async def feedback_stats(_: None = Depends(auth)):
    return STATE["store"].feedback_stats()


@app.get("/api/feedback/samples")
async def feedback_samples(limit: int = 50, _: None = Depends(auth)):
    """判错的样本，用于回填 few-shot / 知识库（人工闭环的材料）。"""
    return {"items": STATE["store"].wrong_samples(limit)}
