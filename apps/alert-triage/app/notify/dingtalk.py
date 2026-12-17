"""钉钉通知：单机器人，按等级分级推送。

同一机器人 → 用前缀与 @ 策略区分等级；P3 不逐条刷屏，由 pipeline 汇总成一条。
发送失败一律只记日志、不抛异常，避免拖垮研判主流程（告警链路优先）。
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import time
import urllib.parse
from typing import Any

import httpx

from app.config import Settings
from app.models import RiskLevel, TriageResult

RISK_ICON = {RiskLevel.P1: "🔴", RiskLevel.P2: "🟠", RiskLevel.P3: "🟡"}
MAX_TEXT = 3800


class DingTalkNotifier:
    def __init__(self, cfg: Settings):
        self.cfg = cfg

    def _signed_url(self) -> str:
        url = self.cfg.dingtalk_webhook
        if not self.cfg.dingtalk_secret:
            return url
        ts = str(round(time.time() * 1000))
        string_to_sign = f"{ts}\n{self.cfg.dingtalk_secret}"
        sign = base64.b64encode(
            hmac.new(self.cfg.dingtalk_secret.encode(), string_to_sign.encode(), hashlib.sha256).digest()
        ).decode()
        sep = "&" if "?" in url else "?"
        return f"{url}{sep}timestamp={ts}&sign={urllib.parse.quote_plus(sign)}"

    async def send_text(self, text: str, at_all: bool = False) -> dict[str, Any]:
        if not self.cfg.dingtalk_enabled:
            return {"ok": False, "skipped": "disabled"}
        if not self.cfg.dingtalk_webhook:
            return {"ok": False, "error": "未配置 webhook"}
        payload = {
            "msgtype": "markdown",
            "markdown": {"title": "告警研判", "text": text[:MAX_TEXT]},
            "at": {"isAtAll": bool(at_all)},
        }
        try:
            async with httpx.AsyncClient(timeout=8.0) as client:
                resp = await client.post(self._signed_url(), json=payload)
            body = resp.json() if resp.text else {}
            ok = resp.status_code == 200 and body.get("errcode", 0) == 0
            return {"ok": ok, "status": resp.status_code, "body": body, "error": "" if ok else str(body)[:200]}
        except Exception as exc:  # noqa: BLE001
            return {"ok": False, "error": str(exc)[:200]}

    # ---------------- 格式化 ----------------
    def render(self, res: TriageResult) -> str:
        icon = RISK_ICON.get(RiskLevel(str(res.risk)), "🟠")
        target = f"{res.namespace}/{res.instance}" if res.namespace else (res.instance or res.alertname)
        lines = [
            f"### {icon} 告警研判 {res.risk} | {res.alertname}",
            f"- **对象**：`{target}`",
            f"- **结论**：{res.summary or '（无）'}",
        ]
        if res.root_cause:
            lines.append(f"- **根因**：{res.root_cause}")
        lines.append(
            f"- **置信度**：{res.confidence:.2f}（来源 {res.confidence_source}"
            + ("，模型结论未采信" if res.degraded else "")
            + "）"
        )
        if res.rule:
            lines.append(f"- **规则**：`{res.rule.rule_id}` · {res.rule.category}")
        if res.context:
            c = res.context
            lines.append(
                f"- **取证**：指标 {len(c.metrics)} / 事件 {len(c.events)} / 日志 {len(c.logs)} / 变更 {len(c.changes)}"
                + (f"；缺：{', '.join(c.unavailable)}" if c.unavailable else "")
            )
        if res.actions:
            lines.append("- **处置建议**")
            lines.extend([f"  {i}. {a}" for i, a in enumerate(res.actions[:5], 1)])
        if res.checks:
            lines.append("- **待确认**")
            lines.extend([f"  - {c}" for c in res.checks[:4]])
        lines.append(f"- **指印**：`{res.fingerprint}` · {res.received_at} · {res.elapsed_ms}ms")
        return "\n".join(lines)

    async def notify(self, res: TriageResult) -> dict[str, Any]:
        at_all = self.cfg.dingtalk_p1_at_all and str(res.risk) == "P1"
        out = await self.send_text(self.render(res), at_all=at_all)
        out["at_all"] = at_all
        return out

    async def notify_batch(self, results: list[TriageResult]) -> dict[str, Any]:
        """P3 聚合：多条低等级结论合成一条，避免刷屏。"""
        if not results:
            return {"ok": False, "skipped": "empty"}
        lines = [f"### 🟡 低等级告警聚合（{len(results)} 条）"]
        for r in results[:15]:
            obj = f"{r.namespace}/{r.instance}" if r.namespace else r.instance
            lines.append(f"- `{r.alertname}` {obj} — {r.summary[:60]}（{r.confidence:.2f}）")
        if len(results) > 15:
            lines.append(f"- …另有 {len(results) - 15} 条，见 /api/alerts")
        return await self.send_text("\n".join(lines), at_all=False)
