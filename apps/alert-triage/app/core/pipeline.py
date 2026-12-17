"""研判主流程（编排层）。

顺序固定，任何一环失败都不允许中断告警链路：
  指纹 → 状态/去重/聚合/抖动/瞬态 → 硬规则 → (取证 + RAG + Skill + 模型) → 融合 → 降噪 → 落库 → 分级通知

快速通道：规则已明确（演练/瞬态/抖动/重复/聚合超限）时直接判定，不调模型，省算力也降时延。
"""
from __future__ import annotations

import asyncio
import re
import time
import uuid
from datetime import datetime, timezone

from app.config import Settings
from app.context.tools import ContextCollector
from app.core.rules import RuleEngine
from app.core.state import StateStore, TransientDetector
from app.llm.client import LlmClient
from app.llm.prompts import build_user_prompt
from app.log import logger
from app.models import (
    AMWebhook,
    Alert,
    LLMVerdict,
    RiskLevel,
    RuleVerdict,
    TriageResult,
    iso,
)
from app.notify.dingtalk import DingTalkNotifier
from app.rag.knowledge import KnowledgeBase
from app.skills.loader import SkillRegistry
from app.storage.db import Store

RISK_ORDER = {"P3": 0, "P2": 1, "P1": 2}


def _level(v: str | RiskLevel) -> str:
    """枚举在 3.11+ 的 str() 是 'RiskLevel.P2'，统一取裸值。"""
    if isinstance(v, RiskLevel):
        return v.value
    s = str(v)
    return s.rsplit(".", 1)[-1] or "P2"


def higher(a: str | RiskLevel, b: str | RiskLevel) -> RiskLevel:
    la, lb = _level(a), _level(b)
    return RiskLevel(la if RISK_ORDER.get(la, 1) >= RISK_ORDER.get(lb, 1) else lb)


class TriagePipeline:
    def __init__(
        self,
        cfg: Settings,
        state: StateStore,
        store: Store,
        engine: RuleEngine,
        collector: ContextCollector,
        kb: KnowledgeBase,
        skills: SkillRegistry,
        llm: LlmClient,
        notifier: DingTalkNotifier,
    ):
        self.cfg = cfg
        self.state = state
        self.store = store
        self.engine = engine
        self.collector = collector
        self.kb = kb
        self.skills = skills
        self.llm = llm
        self.notifier = notifier
        self.transient = TransientDetector(cfg.transient_sec)

    # ---------------- 入口 ----------------
    async def handle_webhook(self, payload: AMWebhook) -> list[TriageResult]:
        results: list[TriageResult] = []
        for alert in payload.alerts:
            try:
                results.append(await self.process(alert))
            except Exception as exc:  # noqa: BLE001
                logger.exception("process 失败: {}", exc)
                results.append(self._fallback(alert, str(exc)))
        await self._flush_p3(results)
        return results

    async def process(self, alert: Alert) -> TriageResult:
        t0 = time.time()
        fp = alert.fp()
        await self.state.bump("received")

        rule = self.engine.match(alert)
        duration = alert.duration_sec()
        base = TriageResult(
            id=uuid.uuid4().hex[:12],
            fingerprint=fp,
            status=alert.status,
            alertname=alert.alertname,
            namespace=alert.namespace,
            instance=alert.instance,
            severity=alert.severity,
            labels=alert.labels,
            annotations=alert.annotations,
            starts_at=alert.startsAt,
            duration_sec=duration,
            category=rule.category,
            risk=rule.risk,
            summary=rule.summary,
            root_cause=(rule.causes[0] if rule.causes else ""),
            actions=list(rule.actions),
            checks=list(rule.checks),
            confidence=rule.confidence,
            confidence_source="rule",
            rule=rule,
        )

        # ---- resolved：只做状态收尾与恢复通知 ----
        if alert.status == "resolved":
            await self.state.record_state(fp, "resolved")
            self.store.upsert(base)
            await self.notifier.send_text(f"### ✅ 已恢复 | {alert.alertname}\n- **对象**：`{alert.namespace}/{alert.instance}`\n- **指印**：`{fp}`")
            base.notified = True
            base.elapsed_ms = int((time.time() - t0) * 1000)
            return base

        # ---- Redis 状态判定 ----
        first_seen = await self.state.claim(fp)
        await self.state.record_state(fp, "firing")
        flapping, flips = await self.state.is_flapping(fp)
        is_transient, _ = self.transient.is_transient(alert)
        agg_count = await self.state.aggregate(alert.alertname, alert.namespace)
        cooldown = await self.state.in_cooldown(fp)
        await self.state.touch_object(
            fp,
            {
                "alertname": alert.alertname,
                "namespace": alert.namespace,
                "instance": alert.instance,
                "risk": str(rule.risk),
                "last": iso(),
            },
        )

        # ---- 快速通道：不调模型 ----
        fast_reason = ""
        if not first_seen:
            fast_reason = f"同指印在 {self.cfg.dedup_ttl}s 内重复上报，复用上次结论"
        elif is_transient:
            fast_reason = f"持续 {duration}s < 瞬态阈值 {self.cfg.transient_sec}s，先观察不打扰"
        elif flapping:
            fast_reason = f"{self.cfg.flap_window}s 内状态翻转 {flips} 次，判定抖动"
        elif rule.noise:
            fast_reason = rule.noise_reason or "规则判定为演练/计划内事件"
        elif cooldown > 0:
            fast_reason = f"冷却窗口剩余 {cooldown}s"

        if fast_reason:
            base.suppressed = True
            base.suppress_reason = fast_reason
            base.noise = True
            base.noise_reason = fast_reason
            base.aggregation_count = agg_count
            base.confidence_source = "rule"
            await self._finalize(base, notify=False)
            await self.state.bump("suppressed")
            base.elapsed_ms = int((time.time() - t0) * 1000)
            return base

        # ---- 取证 + RAG + Skill + 模型 ----
        ctx = await self.collector.collect(alert, rule)
        base.context = ctx

        skill = self.skills.select(alert, rule)
        skill_body = ""
        if skill:
            base.skill = skill.name
            skill_body = skill.body
            for ref in skill.references[:2]:
                try:
                    skill_body += f"\n\n### reference: {ref}\n" + self.skills.read_reference(skill.name, ref)
                except Exception:  # noqa: BLE001
                    pass

        # 检索串只放「现象」：把 causes 塞进来会把知识库带偏到别的场景
        query = " ".join(
            [alert.alertname, rule.category, alert.annotations.get("summary", ""), alert.labels.get("job", "")]
        )
        knowledge = [k for k in await self.kb.search(query) if k.get("score", 0) >= 0.3]
        base.knowledge = [k["source"] for k in knowledge]

        llm_verdict = LLMVerdict(model=self.cfg.llm_model)
        if self.cfg.llm_enabled:
            prompt = build_user_prompt(alert, rule, ctx, knowledge, skill_body)
            llm_verdict = await self.llm.analyze(prompt)
            base.llm = llm_verdict
            await self.state.bump("llm_called" if not llm_verdict.error else "llm_failed")

        self._fuse(base, rule, llm_verdict, duration)

        # ---- 降噪决策 ----
        base.aggregation_count = agg_count
        suppress = base.noise and base.confidence >= self.cfg.llm_min_confidence
        if agg_count > 5 and str(base.risk) != "P1":
            suppress = True
            base.suppress_reason = base.suppress_reason or f"{self.cfg.aggregate_window}s 内同告警已出现 {agg_count} 次，聚合后统一推送"
        base.suppressed = suppress
        if not suppress:
            await self.state.start_cooldown(fp)
            await self.state.open_root_window(alert.alertname)

        await self._finalize(base, notify=not suppress)
        base.elapsed_ms = int((time.time() - t0) * 1000)
        return base

    # ---------------- 融合 ----------------
    @staticmethod
    def _context_blob(ctx) -> str:
        if not ctx:
            return ""
        parts: list[str] = []
        for m in ctx.metrics:
            parts += [m.name, m.query, str(m.latest), m.trend]
        for e in ctx.events:
            parts += [e.object, e.reason, e.message]
        for g in ctx.logs:
            parts += [g.pod, g.message]
        for c in ctx.changes:
            parts += [c.title, c.detail]
        return " ".join(parts).lower()

    @staticmethod
    def _evidence_hits(evidence: str, blob: str) -> bool:
        toks = [t for t in re.findall(r"[a-zA-Z][a-zA-Z0-9._-]{4,}", evidence.lower()) if not t.isdigit()]
        return any(t in blob for t in toks)

    @staticmethod
    def _off_target(llm: LLMVerdict, base: TriageResult) -> str:
        """结论必须锚定告警对象，且不得把 firing 判成「一切正常」。

        两类真实翻车：①被上下文里邻居对象带跑（把 maven-helm-* 的同步成功当主角）；
        ②倒因为果（告警在响，结论却是「状态健康、无需处理」）。命中都不予采信。
        """
        text = f"{llm.summary} {llm.root_cause}"
        low = text.lower()

        healthy = ("状态健康", "状态正常", "一切正常", "无需采取", "无需处理", "无需干预", "不需要处理", "无异常")
        abnormal = ("异常", "失败", "掉线", "未就绪", "不可用", "抓不到", "超时", "不足", "过期", "evicted", "crashloop", "not ready", " down")
        if any(w in text for w in healthy) and not any(w in text for w in abnormal):
            return "模型把 firing 告警判成『一切正常』（倒因为果），结论不予采信"

        anchors = [base.alertname or "", base.namespace or "", base.labels.get("pod", "")]
        inst = base.labels.get("instance", "")
        if inst:
            anchors += [inst, inst.split(":")[0]]
        anchors = [a.lower() for a in anchors if a and len(a) >= 3]
        generic = ("目标 pod", "该 pod", "该实例", "该对象", "告警对象", "上述对象")
        if anchors and not any(a in low for a in anchors) and not any(g in low for g in generic):
            mentioned = set(re.findall(r"[a-z0-9][a-z0-9-]{2,}-[a-z0-9]{5,}-[a-z0-9]{5,}", text))
            who = ", ".join(sorted(mentioned)) or "其他对象"
            return f"模型结论没锚定告警对象（主体跑偏到 {who}）"

        target = base.labels.get("pod", "")
        mentioned_pods = set(re.findall(r"[a-z0-9][a-z0-9-]{2,}-[a-z0-9]{5,}-[a-z0-9]{5,}", text))
        if target and mentioned_pods and not all(p == target or p in target for p in mentioned_pods):
            return f"模型根因指向了非告警对象（{', '.join(sorted(mentioned_pods))} ≠ {target}）"
        return ""

    @staticmethod
    def _pod_just_restarted(ctx, pod_name: str, window_sec: int = 300) -> bool:
        """代码侧独立复核：该 Pod 是否刚启动（重建抖动是唯一允许自动抑制的模型场景）。"""
        if not (ctx and pod_name):
            return False
        for p in ctx.pods:
            if p.get("pod") != pod_name:
                continue
            raw = p.get("start_time") or ""
            try:
                st = datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
            except Exception:  # noqa: BLE001
                return False
            return (datetime.now(timezone.utc) - st).total_seconds() <= window_sec
        return False

    def _fuse(self, base: TriageResult, rule: RuleVerdict, llm: LLMVerdict, duration: int | None) -> None:
        accepted = llm.accepted and not llm.error
        note = ""

        # 护栏一：模型没给证据，说明它在猜 → 置信度降权
        if accepted and not llm.evidence:
            base.confidence = round(llm.confidence * 0.6, 3)
            accepted = base.confidence >= self.cfg.llm_min_confidence
            note = "模型未列出证据，置信度降权后" + ("仍采信" if accepted else "不予采信")

        # 护栏二：上下文没有「异常信号」→ 模型根因无依据，一律不采信
        # 注意：指标有数据点但值恒为 0 不算信号（那恰恰说明没掉线）
        ctx = base.context
        metric_signal = bool(ctx and any(m.points and (m.latest or 0) != 0 for m in ctx.metrics))
        event_signal = bool(ctx and ctx.events)
        log_signal = bool(ctx and ctx.logs)
        sources = sum([metric_signal, event_signal, log_signal])
        if accepted and sources == 0:
            accepted = False
            note = "取证未复现异常（指标为 0 或无数据、无事件、无日志），模型结论无证据支撑，不予采信"

        # 护栏三：证据必须能在上下文中核对，且不得残留占位符（防止照抄样例）
        blob = self._context_blob(ctx)
        ev = llm.evidence or []
        placeholder = any("<" in e or ">" in e for e in ev)
        verified = sum(1 for e in ev if self._evidence_hits(e, blob))
        evidence_ok = bool(ev) and not placeholder and verified * 2 >= len(ev)
        if accepted and not evidence_ok:
            base.confidence = round(base.confidence * 0.5, 3)
            accepted = base.confidence >= self.cfg.llm_min_confidence
            note = (
                f"模型证据不可核对（{verified}/{len(ev)} 条命中"
                + ("，含占位符" if placeholder else "")
                + "），置信度降权后"
                + ("仍采信" if accepted else "不予采信")
            )

        # 护栏四：根因主语必须是告警对象本身
        off_target = self._off_target(llm, base) if accepted else ""
        if off_target:
            accepted = False
            note = off_target + "，结论不予采信"

        base.degraded = not accepted

        if accepted:
            base.confidence_source = "fused"
            base.confidence = round(min(1.0, max(llm.confidence, rule.confidence * 0.85)), 3)
            base.summary = llm.summary or base.summary
            base.root_cause = llm.root_cause or base.root_cause
            base.risk = higher(rule.risk, llm.risk)
            if llm.category and not rule.matched:
                base.category = llm.category
            if llm.actions:
                # 规则动作保底在前（确定性），模型动作补充在后，去重
                merged = list(dict.fromkeys([*llm.actions, *rule.actions]))[:6]
                base.actions = merged
            # 抑制 = 不打扰人，门槛最高：证据可核对 + 代码侧独立复核（Pod 刚重建）
            pod_name = base.labels.get("pod", "")
            pod_age_ok = self._pod_just_restarted(ctx, pod_name)
            suppress_ok = bool(llm.suppress and evidence_ok and pod_age_ok)
            base.noise = rule.noise or suppress_ok
            base.noise_reason = rule.noise_reason or (llm.suppress_reason if suppress_ok else "")
            if llm.suppress and not suppress_ok:
                why = "证据不可核对" if not evidence_ok else "代码侧未复核到该对象刚重建"
                base.checks = list(dict.fromkeys([*(base.checks or []), f"模型建议抑制但{why}，已忽略该建议"]))
        else:
            base.confidence_source = "rule"
            base.confidence = rule.confidence if rule.matched else 0.3
            base.risk = rule.risk
            base.summary = base.summary or (base.annotations.get("summary", "") or base.alertname)
            base.noise = rule.noise
            base.noise_reason = rule.noise_reason
            if llm.error:
                base.checks = list(dict.fromkeys([*(base.checks or []), f"模型不可用：{llm.error[:80]}"]))
            elif llm.confidence and llm.confidence < self.cfg.llm_min_confidence:
                base.checks = list(dict.fromkeys([*(base.checks or []), f"模型置信度仅 {llm.confidence:.2f}，结论仅供参考"]))
            if note:
                base.checks = list(dict.fromkeys([*(base.checks or []), note]))
            if sources == 0:
                base.checks = list(dict.fromkeys([*(base.checks or []), "取证为空：先确认 Prometheus / K8s API / ELK 是否可达，再谈根因"]))

        # 规则未匹配且模型也不可用：至少把等级抬到与 severity 一致，避免漏报
        if not rule.matched and base.degraded and base.severity == "critical":
            base.risk = RiskLevel.P1

    # ---------------- 收尾 ----------------
    async def _finalize(self, res: TriageResult, notify: bool) -> None:
        res.notified = False
        try:
            self.store.upsert(res)
        except Exception as exc:  # noqa: BLE001
            logger.error("落库失败 {}: {}", res.fingerprint, exc)

        if notify and str(res.risk) in ("P1", "P2"):
            out = await self.notifier.notify(res)
            res.notified = bool(out.get("ok"))
            res.notify_channel = "dingtalk" if res.notified else f"failed:{out.get('error', '')[:60]}"
            await self.state.bump("notified" if res.notified else "notify_failed")
            logger.info(
                "推送 {} {} -> ok={} at_all={} err={}",
                res.risk, res.alertname, out.get("ok"), out.get("at_all"), str(out.get("error", ""))[:80],
            )
            try:
                self.store.update_result(res)      # 用推送后的状态覆盖快照
            except Exception as exc:  # noqa: BLE001
                logger.error("刷新结论失败 {}: {}", res.fingerprint, exc)
        try:
            await self.state.cache_result(res)
        except Exception:  # noqa: BLE001
            pass

    async def _flush_p3(self, results: list[TriageResult]) -> None:
        p3 = [r for r in results if str(r.risk) == "P3" and not r.suppressed and not r.notified]
        if not p3:
            return
        out = await self.notifier.notify_batch(p3)
        if out.get("ok"):
            for r in p3:
                r.notified = True
                r.notify_channel = "dingtalk-batch"
        await self.state.bump("notified_batch" if out.get("ok") else "notify_failed")

    def _fallback(self, alert: Alert, err: str) -> TriageResult:
        """最外层兜底：任何异常都要产出一条可读结论，绝不让 webhook 500。"""
        rule = self.engine.match(alert)
        return TriageResult(
            id=uuid.uuid4().hex[:12],
            fingerprint=alert.fp(),
            status=alert.status,
            alertname=alert.alertname,
            namespace=alert.namespace,
            instance=alert.instance,
            severity=alert.severity,
            labels=alert.labels,
            annotations=alert.annotations,
            starts_at=alert.startsAt,
            category=rule.category,
            risk=rule.risk,
            summary=rule.summary or alert.alertname,
            root_cause=f"研判流程异常，已降级为规则结论：{err[:120]}",
            actions=rule.actions,
            checks=["检查研判服务日志 logs/triage.log"],
            confidence=0.3,
            degraded=True,
        )


class P3Aggregator:
    """P3 聚合落盘：窗口内未推送的低等级结论定期合并推送。"""

    def __init__(self, pipeline: TriagePipeline, interval: int):
        self.pipeline = pipeline
        self.interval = interval
        self.buffer: list[TriageResult] = []
        self._task: asyncio.Task | None = None

    def add(self, res: TriageResult) -> None:
        self.buffer.append(res)

    async def _loop(self) -> None:
        while True:
            await asyncio.sleep(self.interval)
            if not self.buffer:
                continue
            batch, self.buffer = self.buffer, []
            try:
                await self.pipeline.notifier.notify_batch(batch)
            except Exception as exc:  # noqa: BLE001
                logger.error("P3 聚合推送失败: {}", exc)

    def start(self) -> None:
        if not self._task:
            self._task = asyncio.create_task(self._loop())

    async def stop(self) -> None:
        if self._task:
            self._task.cancel()
            self._task = None


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")
