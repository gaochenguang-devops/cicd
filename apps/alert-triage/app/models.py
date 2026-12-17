"""领域模型：Alertmanager 载荷、规则结论、上下文、模型结论、最终研判结果。

所有跨模块传递的数据都在这里定义，避免 dict 满天飞。
"""
from __future__ import annotations

import hashlib
from datetime import datetime, timezone
from enum import Enum
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


def iso(dt: datetime | None = None) -> str:
    return (dt or utcnow()).astimezone().isoformat(timespec="seconds")


class RiskLevel(str, Enum):
    P1 = "P1"
    P2 = "P2"
    P3 = "P3"


class Alert(BaseModel):
    """Alertmanager v4 的单条 alert。"""

    model_config = ConfigDict(extra="allow")

    status: str = "firing"
    labels: dict[str, str] = Field(default_factory=dict)
    annotations: dict[str, str] = Field(default_factory=dict)
    startsAt: str = ""
    endsAt: str = ""
    generatorURL: str = ""
    fingerprint: str = ""

    @property
    def alertname(self) -> str:
        return self.labels.get("alertname", "unknown")

    @property
    def namespace(self) -> str:
        return self.labels.get("namespace", "")

    @property
    def instance(self) -> str:
        return self.labels.get("instance", "")

    @property
    def severity(self) -> str:
        return self.labels.get("severity", "")

    def started_at(self) -> datetime | None:
        try:
            return datetime.fromisoformat(self.startsAt.replace("Z", "+00:00"))
        except Exception:  # noqa: BLE001
            return None

    def duration_sec(self) -> int | None:
        start = self.started_at()
        if not start:
            return None
        return max(0, int((utcnow() - start).total_seconds()))

    def fp(self) -> str:
        """fingerprint：聚合与去重的主键，只取能唯一定位「一个对象」的标签。"""
        if self.fingerprint:
            return self.fingerprint
        keys = ("alertname", "namespace", "instance", "pod", "job", "container", "mountpoint")
        seed = "|".join(f"{k}={self.labels.get(k, '')}" for k in keys)
        return hashlib.sha1(seed.encode()).hexdigest()[:20]


class AMWebhook(BaseModel):
    """POST /webhook/alertmanager 的载荷。"""

    model_config = ConfigDict(extra="allow")

    version: str = "4"
    groupKey: str = ""
    truncatedAlerts: int = 0
    status: str = "firing"
    receiver: str = ""
    groupLabels: dict[str, str] = Field(default_factory=dict)
    commonLabels: dict[str, str] = Field(default_factory=dict)
    commonAnnotations: dict[str, str] = Field(default_factory=dict)
    externalURL: str = ""
    alerts: list[Alert] = Field(default_factory=list)

    @field_validator("alerts")
    @classmethod
    def _need_alerts(cls, v: list[Alert]) -> list[Alert]:
        return v


class MetricSeries(BaseModel):
    name: str
    query: str
    unit: str = ""
    points: list[tuple[float, float]] = Field(default_factory=list)   # (ts, value)
    trend: str = ""                                                  # rising/falling/flat/spike
    latest: float | None = None
    error: str = ""


class EventItem(BaseModel):
    ts: str
    type: str = ""
    reason: str = ""
    object: str = ""
    message: str = ""


class LogItem(BaseModel):
    ts: str
    namespace: str = ""
    pod: str = ""
    level: str = ""
    message: str = ""


class ChangeItem(BaseModel):
    source: str                      # argocd / gitlab / jenkins
    ts: str = ""
    title: str = ""
    detail: str = ""


class ContextBundle(BaseModel):
    window: dict[str, str] = Field(default_factory=dict)             # start/end ISO
    metrics: list[MetricSeries] = Field(default_factory=list)
    events: list[EventItem] = Field(default_factory=list)
    logs: list[LogItem] = Field(default_factory=list)
    changes: list[ChangeItem] = Field(default_factory=list)
    pods: list[dict[str, Any]] = Field(default_factory=list)      # 命名空间 Pod 快照，用于判断重建
    unavailable: list[str] = Field(default_factory=list)             # 取不到的数据源，显式声明不编造
    notes: list[str] = Field(default_factory=list)

    def is_empty(self) -> bool:
        return not (self.metrics or self.events or self.logs or self.changes)


class RuleVerdict(BaseModel):
    """硬规则结论。规则是确定性的，confidence 给 1.0，模型不得覆盖它的降噪结论。"""

    matched: bool = False
    rule_id: str = ""
    category: str = "未分类"
    risk: RiskLevel = RiskLevel.P2
    confidence: float = 1.0
    summary: str = ""
    causes: list[str] = Field(default_factory=list)
    checks: list[str] = Field(default_factory=list)
    actions: list[str] = Field(default_factory=list)
    suppressions: list[str] = Field(default_factory=list)
    noise: bool = False
    noise_reason: str = ""
    promql: list[dict[str, str]] = Field(default_factory=list)
    log_query: str = ""


class LLMVerdict(BaseModel):
    """模型的结构化输出。"""

    summary: str = ""
    root_cause: str = ""
    risk: RiskLevel = RiskLevel.P2
    confidence: float = 0.0
    actions: list[str] = Field(default_factory=list)
    evidence: list[str] = Field(default_factory=list)
    suppress: bool = False
    suppress_reason: str = ""
    category: str = ""
    model: str = ""
    latency_ms: int = 0
    accepted: bool = False            # 置信度是否达标
    error: str = ""


class TriageResult(BaseModel):
    """最终结论：规则 + 上下文 + 模型 + 降噪决策的融合结果。"""

    id: str
    fingerprint: str
    received_at: str = Field(default_factory=iso)
    status: str = "firing"

    alertname: str = ""
    namespace: str = ""
    instance: str = ""
    severity: str = ""
    labels: dict[str, str] = Field(default_factory=dict)
    annotations: dict[str, str] = Field(default_factory=dict)
    starts_at: str = ""
    duration_sec: int | None = None

    category: str = "未分类"
    risk: RiskLevel = RiskLevel.P2
    summary: str = ""
    root_cause: str = ""
    actions: list[str] = Field(default_factory=list)
    checks: list[str] = Field(default_factory=list)

    confidence: float = 0.0
    confidence_source: Literal["rule", "llm", "fused"] = "rule"

    rule: RuleVerdict | None = None
    llm: LLMVerdict | None = None
    context: ContextBundle | None = None
    skill: str = ""
    knowledge: list[str] = Field(default_factory=list)

    noise: bool = False
    noise_reason: str = ""
    suppressed: bool = False
    suppress_reason: str = ""
    duplicate_of: str = ""
    aggregation_count: int = 1

    notified: bool = False
    notify_channel: str = ""
    degraded: bool = False            # 模型/上下文降级时置位
    elapsed_ms: int = 0

    model_config = ConfigDict(use_enum_values=True, validate_assignment=True)

    def brief(self) -> dict[str, Any]:
        return {
            "fingerprint": self.fingerprint,
            "alertname": self.alertname,
            "namespace": self.namespace,
            "risk": self.risk,
            "confidence": round(self.confidence, 2),
            "noise": self.noise,
            "suppressed": self.suppressed,
            "summary": self.summary,
        }


class FeedbackIn(BaseModel):
    """人工反馈：判断对/错、真实等级、备注。用于修 prompt 与知识库。"""

    fingerprint: str
    correct: bool = True
    expected_risk: RiskLevel | None = None
    expected_noise: bool | None = None
    note: str = ""
    reviewer: str = ""


class ApprovalIn(BaseModel):
    tool: str
    args: dict[str, Any] = Field(default_factory=dict)
    reason: str = ""


class ToolSpec(BaseModel):
    """tools.json 里的工具声明（OpenAI function calling schema + 风险等级）。"""

    name: str
    description: str
    risk: Literal["read", "inspect", "write"] = "read"
    requires_approval: bool = False
    parameters: dict[str, Any] = Field(default_factory=dict)

    def openai_schema(self) -> dict[str, Any]:
        return {
            "type": "function",
            "function": {
                "name": self.name,
                "description": self.description,
                "parameters": self.parameters or {"type": "object", "properties": {}},
            },
        }
