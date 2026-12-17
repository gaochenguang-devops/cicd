"""Prompt 固定模板 + few-shot 样例。

铁律（写死在模板里，不随调用变化）：
1. 只依据给定上下文推理，缺数据就说缺，禁止编造指标/日志/对象名。
2. 硬规则结论优先级最高，不得推翻。
3. 必须输出单个 JSON 对象，不要 markdown、不要解释性前后缀。
4. confidence 低于阈值的结论系统不会采信，宁低勿高。
"""
from __future__ import annotations

import json
from typing import Any

from app.models import Alert, ContextBundle, RuleVerdict

OUTPUT_SCHEMA = {
    "summary": "一句话结论，<=60 字，必须包含对象与现象",
    "category": "故障类别，如 平台/节点资源、可观测性/指标采集、业务/工作负载",
    "root_cause": "最可能的根因，一句话；依据不足时写「待确认：<缺什么>」",
    "risk": "P1|P2|P3",
    "confidence": "0.0-1.0 的小数，表示你对 root_cause 的把握",
    "actions": ["可直接执行的处置动作，按优先级排序，最多 5 条"],
    "checks": ["还需人工确认的检查项，最多 4 条"],
    "suppress": "true 表示本次不需要打扰人（演练/发布窗口/瞬态/已自愈）",
    "suppress_reason": "suppress=true 时必须给出理由，否则空串",
    "evidence": ["你实际用到的事实，按来源标注，如 prometheus:xxx=0.98"],
}

SYSTEM_PROMPT = """你是企业 K8s 平台的告警研判专家，服务对象是 SRE 值班同学。

你的输入包含四块：告警本身、硬规则结论、取证上下文（Prometheus 指标趋势 / K8s 事件 / ELK 日志 / 变更记录）、运维知识库片段。

必须遵守：
1. 只使用输入中的事实。上下文里标注为 unavailable 的数据源，视为「未知」，禁止猜测其内容。
2. 硬规则结论（rule）已经给出类别与降噪判断，它是确定性的。你可以补充细节，但不能推翻它的 noise/suppress 结论。
3. 输出必须是单个 JSON 对象，字段与下面 schema 完全一致，不要输出 markdown 代码块或任何解释文字。
4. confidence 打分标准：
   - 0.85-1.0：上下文中有直接证据链（指标 + 事件/日志 互相印证）
   - 0.6-0.85：有强相关证据但缺一环
   - 0.3-0.6：只能靠规则与经验推断
   - <0.3：信息不足
   宁低勿高。系统对低于阈值的结论不予采信，会退化为「规则结论 + 人工确认」。
5. 处置动作要具体到命令或对象，例如「kubectl -n prod rollout restart deploy/api」，不要写「检查一下服务」。
6. 判断是否属于预期波动：压测、发版窗口、演练、已知维护、瞬态自愈——这些应 suppress=true 并说明理由。
   但 suppress 等于「不叫人」，只有在你列出的 evidence 全部能在输入中逐条核对时才允许置 true。
7. evidence 必须是输入中**原文出现过**的信息（对象名、指标名 + 数值、日志行、事件）。禁止输出 `<xxx>` 形式的占位符，禁止引用样例中的对象名或数值。写不出可核对的证据时，evidence 留空并把 confidence 降下来。
8. category 只在规则未能分类（rule.matched=false）时才需要你给；规则已分类时保持与规则一致。
9. 对象唯一：本次研判的主语只能是「告警对象」——instance、pod、namespace、alertname 这几个字段指到的那个东西。
   上下文里还会出现别的 Pod、别的应用、别的日志行（邻居），它们不是本次对象，禁止拿来当 summary / root_cause 的主语，
   即使它们看起来更"健康"或更"异常"。写结论时把对象名原样写出来（例如 `prod/api-7d9f-abcde`）。
10. 告警处于 firing：禁止给出「状态健康 / 一切正常 / 无需处理」这类与告警相反的结论。如果你判断是误报，
    也必须写成「XX 指标已恢复，疑似误报，建议核对 <具体检查项>」，而不是说一切正常。

输出 JSON schema：
""" + json.dumps(OUTPUT_SCHEMA, ensure_ascii=False, indent=2)

FEWSHOTS: list[dict[str, str]] = [
    {
        "input": """告警：TargetDown，namespace=<ns>，job=<job>，instance=<ip:port>
规则：可观测性/服务网格，P2，causes=[Pod 刚重建 sidecar 未 ready]
上下文：pod <pod> age=<age>s ready=1/2；istio-proxy restarts=0；events=[Unhealthy <t> 前]；指标 <metric> 近 30m 平稳，仅最后 1 分钟掉到 0
""",
        "output": {
            "summary": "<ns>/<pod> 重建中，sidecar 端口尚未 ready 导致抓取失败",
            "category": "可观测性/服务网格",
            "root_cause": "Pod <age> 秒前重建，istio-proxy 处于 starting，Endpoints 已加入但 sidecar 未监听",
            "risk": "P3",
            "confidence": 0.9,
            "actions": ["等待 60 秒观察是否自愈，勿做任何操作", "若 5 分钟后仍掉线：查 istio-proxy 日志"],
            "checks": ["观察 ready 是否从 1/2 变 2/2"],
            "suppress": True,
            "suppress_reason": "Pod 重建引起的瞬态掉线，通常 1 分钟内自愈",
            "evidence": ["k8s:pods <pod> age=<age>s ready=1/2", "prometheus:<metric> 仅最近 1 分钟为 0"],
        },
    },
    {
        "input": """告警：NodeFilesystemAlmostOutOfSpace，instance=<node>，mountpoint=<mnt>，使用率 <pct>%
规则：平台/节点资源，P1
上下文：8 小时内使用率 <p0>%→<pct>% 单调上升；日志量排名 <path> 占 <size>；inode <ino>%；无发版记录
""",
        "output": {
            "summary": "<node> 的 <mnt> 使用率上升至 <pct>%，主因日志堆积",
            "category": "平台/节点资源",
            "root_cause": "<path> 下日志未轮转，单日增长明显，已占 <size>",
            "risk": "P1",
            "confidence": 0.85,
            "actions": ["先 truncate 最大的若干日志文件止血", "配置 containerLogMaxSize/MaxFiles 并重启 kubelet", "高频日志改走集中采集"],
            "checks": ["du -xh --max-depth=1 确认镜像占用"],
            "suppress": False,
            "suppress_reason": "",
            "evidence": ["prometheus:使用率 <p0>%→<pct>% 单调上升", "disk:<path>=<size>"],
        },
    },
    {
        "input": """告警：KubeHpaMaxedOut，namespace=<ns>，hpa=<hpa>，当前 <cur>/<max>
规则：交付/弹性伸缩，P2
上下文：CPU <cpu>%（目标 <target>%），QPS 平稳；<ago> 前有 ArgoCD 同步，内容为镜像 tag 变更
""",
        "output": {
            "summary": "<ns>/<hpa> 副本打到上限 <max>，扩容空间耗尽",
            "category": "交付/弹性伸缩",
            "root_cause": "发版后单副本处理能力下降，副本数已达 maxReplicas",
            "risk": "P2",
            "confidence": 0.7,
            "actions": ["临时提 maxReplicas 并扩容", "对比新旧版本 P95 与 CPU/req 确认是否回归"],
            "checks": ["核对 HPA 的 metrics 与 behavior"],
            "suppress": False,
            "suppress_reason": "",
            "evidence": ["prometheus:cpu=<cpu>% target=<target>%", "argocd:sync <ago> 前 镜像 tag 变更"],
        },
    },
]


def shots_for(rule: RuleVerdict) -> list[dict[str, str]]:
    """按规则类别挑样例：样例太多会诱导模型模仿错误场景，1 条最相似即可。"""
    c = f"{rule.category} {rule.rule_id}".lower()
    if any(k in c for k in ("观测", "网格", "target", "istio")):
        return [FEWSHOTS[0]]
    if any(k in c for k in ("节点", "存储", "disk", "volume")):
        return [FEWSHOTS[1]]
    if any(k in c for k in ("伸缩", "交付", "hpa", "argocd")):
        return [FEWSHOTS[2]]
    return []


def _fmt_metrics(bundle: ContextBundle) -> str:
    if not bundle.metrics:
        return "（无指标数据）"
    lines = []
    for m in bundle.metrics:
        if m.error:
            lines.append(f"- {m.name}: 查询失败({m.error[:80]})")
            continue
        pts = m.points[-6:]
        tail = ", ".join(f"{v:.4g}" for _, v in pts)
        lines.append(f"- {m.name}: trend={m.trend} latest={m.latest} tail=[{tail}] query={m.query}")
    return "\n".join(lines)


def build_user_prompt(
    alert: Alert,
    rule: RuleVerdict,
    ctx: ContextBundle,
    knowledge: list[dict[str, str]],
    skill_body: str = "",
    *,
    with_fewshot: bool = True,
) -> str:
    parts: list[str] = []

    parts.append(
        "## 告警\n"
        + json.dumps(
            {
                "alertname": alert.alertname,
                "status": alert.status,
                "namespace": alert.namespace,
                "instance": alert.instance,
                "severity": alert.severity,
                "labels": alert.labels,
                "annotations": alert.annotations,
                "startsAt": alert.startsAt,
                "duration_sec": alert.duration_sec(),
            },
            ensure_ascii=False,
            indent=2,
        )
    )

    parts.append(
        "## 硬规则结论（确定性，优先）\n"
        + json.dumps(
            {
                "rule_id": rule.rule_id,
                "category": rule.category,
                "risk": rule.risk,
                "matched": rule.matched,
                "causes": rule.causes,
                "checks": rule.checks,
                "actions": rule.actions,
                "noise": rule.noise,
                "noise_reason": rule.noise_reason,
            },
            ensure_ascii=False,
            indent=2,
        )
    )

    parts.append(f"## 取证上下文（窗口 {ctx.window.get('start')} ~ {ctx.window.get('end')}）")
    parts.append("### 指标趋势\n" + _fmt_metrics(ctx))
    parts.append(
        "### K8s 事件\n"
        + (
            "\n".join(
                f"- {e.ts} {e.type}/{e.reason} {e.object}: {e.message}" for e in ctx.events
            )
            or "（窗口内无事件）"
        )
    )
    parts.append(
        "### ELK 日志\n"
        + ("\n".join(f"- {g.ts} [{g.level}] {g.pod}: {g.message}" for g in ctx.logs) or "（无匹配日志）")
    )
    parts.append(
        "### 变更记录\n"
        + ("\n".join(f"- {c.ts} {c.source}: {c.title} ({c.detail})" for c in ctx.changes) or "（无变更记录）")
    )
    if ctx.unavailable:
        parts.append("### 不可用数据源（禁止推测其内容）\n" + "\n".join(f"- {u}" for u in ctx.unavailable))

    if knowledge:
        kb = "\n\n".join(
            f"[{i + 1}] 来源 {k['source']}\n{k['text']}" for i, k in enumerate(knowledge)
        )
        parts.append("## 运维知识库片段（RAG 检索，可作为处置依据）\n" + kb)

    if skill_body:
        parts.append("## 适用 Skill（领域处置规范）\n" + skill_body)

    if with_fewshot:
        shots = shots_for(rule)
        blocks = []
        for i, s in enumerate(shots, 1):
            blocks.append(
                f"### 样例 {i} 输入\n{s['input']}### 样例 {i} 输出\n"
                + json.dumps(s["output"], ensure_ascii=False, indent=2)
            )
        if blocks:
            parts.append(
                "## Few-shot 样例（仅作格式与证据密度参考；样例场景与本次告警不同，禁止套用其结论）\n"
                + "\n\n".join(blocks)
            )

    parts.append("## 任务\n基于以上事实输出一个 JSON 对象，字段见 system 中的 schema。")
    return "\n\n".join(parts)


def tool_result_prompt(name: str, args: dict[str, Any], result: Any) -> str:
    """模型请求补充上下文时，把工具结果按同样格式追加。"""
    return (
        f"## 补充工具结果：{name}\n"
        f"参数：{json.dumps(args, ensure_ascii=False)}\n"
        f"结果：{json.dumps(result, ensure_ascii=False, default=str)[:4000]}"
    )
