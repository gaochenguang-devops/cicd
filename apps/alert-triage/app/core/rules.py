"""硬规则层（第一判定者）。

规则是确定性的：命中后直接给出分类、等级、检查项与降噪判断，confidence=1.0。
模型只能在规则之上「补充」，不能推翻规则给出的 noise/suppress 结论。

新增规则只需要在 RULES 里加一个 Rule，不需要改引擎。
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field

from app.models import Alert, RiskLevel, RuleVerdict


class SafeDict(dict):
    def __missing__(self, key):  # noqa: D105
        return f"<{key}>"


def _ctx(alert: Alert) -> SafeDict:
    base = SafeDict({k: v for k, v in alert.labels.items()})
    base.update({f"ann_{k}": v for k, v in alert.annotations.items()})
    base["alertname"] = alert.alertname
    base["namespace"] = alert.namespace
    base["instance"] = alert.instance
    base["pod"] = alert.labels.get("pod", "<pod>")
    base["job"] = alert.labels.get("job", "")
    return base


_PLACEHOLDER = re.compile(r"\{([a-z][a-z0-9_]*)\}")


def _fmt(tpl: str, ctx: dict) -> str:
    """只替换 {小写标识符}，刻意不用 str.format，避免和 kubectl jsonpath 的 {} 冲突。"""
    return _PLACEHOLDER.sub(lambda m: str(ctx.get(m.group(1), "{" + m.group(1) + "}")), tpl)


@dataclass
class Rule:
    id: str
    pattern: str                                  # alertname 正则（fullmatch）
    category: str
    risk: RiskLevel
    summary: str
    causes: list[str] = field(default_factory=list)
    checks: list[str] = field(default_factory=list)
    actions: list[str] = field(default_factory=list)
    promql: list[dict[str, str]] = field(default_factory=list)
    log_query: str = ""
    labels: dict[str, str] = field(default_factory=dict)     # 附加标签条件（支持 re:）
    priority: int = 0
    suppress_hint: str = ""

    def matches(self, alert: Alert) -> bool:
        if not re.fullmatch(self.pattern, alert.alertname, re.I):
            return False
        for key, want in self.labels.items():
            actual = alert.labels.get(key, "")
            if want.startswith("re:"):
                if not re.fullmatch(want[3:], actual, re.I):
                    return False
            elif actual != want:
                return False
        return True

    def render(self, alert: Alert) -> RuleVerdict:
        c = _ctx(alert)
        noise, reason = _noise_from_annotations(alert)
        return RuleVerdict(
            matched=True,
            rule_id=self.id,
            category=self.category,
            risk=self.risk,
            confidence=1.0,
            summary=_fmt(self.summary, c),
            causes=[_fmt(x, c) for x in self.causes],
            checks=[_fmt(x, c) for x in self.checks],
            actions=[_fmt(x, c) for x in self.actions],
            suppressions=[self.suppress_hint] if self.suppress_hint else [],
            noise=noise,
            noise_reason=reason,
            promql=[{"name": q["name"], "query": _fmt(q["query"], c)} for q in self.promql],
            log_query=_fmt(self.log_query, c) if self.log_query else "",
        )


def _noise_from_annotations(alert: Alert) -> tuple[bool, str]:
    blob = " ".join(alert.annotations.values()).lower()
    for word in ("演练", "测试告警", "test alert", "drill", "maintenance", "计划内"):
        if word.lower() in blob:
            return True, f"annotations 含「{word}」，判定为演练/计划内事件"
    return False, ""


RULES: list[Rule] = [
    Rule(
        id="istio-sidecar-target",
        pattern=r"TargetDown",
        labels={"job": "re:istio-mesh"},
        priority=120,
        category="可观测性/服务网格",
        risk=RiskLevel.P2,
        summary="{namespace}/{pod} 的 sidecar 15020 端口抓不到，属采集面异常而非业务端口故障。",
        causes=[
            "Pod 刚重建，sidecar 未 ready（15–60s 自愈）",
            "istio-proxy 启动失败（iptables/cert/xDS）",
            "Pod 处于 Terminating，Endpoints 尚未摘除",
        ],
        checks=[
            "kubectl -n {namespace} describe pod {pod} | tail -30",
            "kubectl -n {namespace} logs {pod} -c istio-proxy --tail=50",
            "kubectl -n {namespace} get pod {pod} -o jsonpath='{range .status.containerStatuses[*]}{.name}={.ready} {end}'",
        ],
        actions=[
            "Pod 年龄 < 5 分钟且已 ready：判重建抖动，加 5m silence 即可",
            "istio-proxy 非 ready：rollout restart 该工作负载",
            "多命名空间同时出现：查 istiod 与 CA",
        ],
        promql=[
            {"name": "全集群 istio-mesh 掉线数", "query": 'count(up{job="istio-mesh"} == 0) or vector(0)'},
            {"name": "该 Pod 重启次数", "query": 'kube_pod_container_status_restarts_total{namespace="{namespace}",pod="{pod}"} or vector(0)'},
        ],
        log_query='kubernetes.pod.name:"{pod}" and (error or "failed to start")',
    ),
    Rule(
        id="target-down",
        pattern=r"TargetDown",
        priority=100,
        category="可观测性/指标采集",
        risk=RiskLevel.P2,
        summary="job={job} 的 target {instance} 连续 2 分钟抓不到，该目标指标全部缺失。",
        causes=[
            "目标 Pod 重启/被删，Endpoints 变更而 ServiceMonitor 未跟上",
            "exporter 端口/路径变更或进程退出",
            "exporter 容器 CrashLoop，Pod 仍 Running 导致 Endpoints 不摘除",
            "NetworkPolicy 或 mTLS 阻断指标端口",
        ],
        checks=[
            "kubectl -n {namespace} get ep -o wide",
            "kubectl -n {namespace} get pod -o wide",
            "Prometheus → Targets 搜该 instance 看 Last Scrape error",
        ],
        actions=[
            "同命名空间多个 target 一起掉：先查采集器/网络，别逐个修",
            "单目标：滚动重启工作负载或修 ServiceMonitor",
        ],
        promql=[
            {"name": "该 target 的 up", "query": 'up{job="{job}",instance="{instance}"}'},
            {"name": "同 job 存活目标数", "query": 'count(up{job="{job}"} == 1)'},
        ],
    ),
    Rule(
        id="pod-workload",
        pattern=r"(KubePod.*|Pod.*|KubeDeploymentReplicasMismatch|KubeStatefulSetReplicasMismatch)",
        priority=85,
        category="业务/工作负载",
        risk=RiskLevel.P1,
        summary="{namespace}/{pod} 触发 {alertname}：{ann_description}",
        causes=[
            "容器退出（配置错/依赖不可达/探针过严）",
            "OOMKilled 或节点内存压力驱逐",
            "镜像拉取失败（Harbor 不可达/tag 不存在/secret 缺失）",
            "资源不足 Pending（request 过大或 PVC 未绑定）",
        ],
        checks=[
            "kubectl -n {namespace} get pod {pod} -o wide",
            "kubectl -n {namespace} logs {pod} --previous --tail=80",
            "kubectl -n {namespace} describe pod {pod} | tail -40",
        ],
        actions=[
            "OOMKilled：先 kubectl top 看真实用量，再决定提 limit 还是查泄漏",
            "ImagePullBackOff：节点 curl Harbor + 核对 imagePullSecret",
            "Pending：kubectl describe node 看 Allocated resources",
        ],
        promql=[
            {"name": "重启次数", "query": 'kube_pod_container_status_restarts_total{namespace="{namespace}",pod="{pod}"}'},
            {"name": "最近退出原因", "query": 'kube_pod_container_status_last_terminated_reason{namespace="{namespace}",pod="{pod}"}'},
        ],
        log_query='kubernetes.pod.name:"{pod}" and (error or exception or fatal)',
    ),
    Rule(
        id="node-disk",
        pattern=r"(NodeDisk.*|NodeFilesystem.*|NodeInode.*|NodeRAID.*)",
        priority=80,
        category="平台/节点资源",
        risk=RiskLevel.P1,
        summary="节点 {instance} 的 {mountpoint} 使用率超阈值（{alertname}），磁盘满会连锁触发驱逐与 etcd 写入失败。",
        causes=[
            "容器日志未轮转（/var/log/pods）",
            "containerd 镜像未 GC（/var/lib/containerd）",
            "Prometheus/Thanos 本地数据无 retention.size",
            "Evicted Pod 残留与临时文件",
            "inode 耗尽：海量小文件",
        ],
        checks=[
            "df -hT",
            "df -i",
            "du -xh --max-depth=1 / 2>/dev/null | sort -h | tail -15",
        ],
        actions=[
            "日志类：truncate 超大容器日志，并配 containerLogMaxSize/MaxFiles",
            "镜像类：crictl rmi --prune",
            "根治：监控加 retention.size，日志加轮转",
        ],
        promql=[
            {"name": "该挂载点使用率", "query": '1 - node_filesystem_avail_bytes{instance="{instance}",mountpoint="{mountpoint}"} / node_filesystem_size_bytes{instance="{instance}",mountpoint="{mountpoint}"}'},
            {"name": "inode 使用率", "query": '1 - node_filesystem_files_free{instance="{instance}",mountpoint="{mountpoint}"} / node_filesystem_files{instance="{instance}",mountpoint="{mountpoint}"}'},
        ],
    ),
    Rule(
        id="node-resource",
        pattern=r"(NodeMemory.*|NodeCPU.*|NodeLoad.*|NodePressure.*)",
        priority=75,
        category="平台/节点资源",
        risk=RiskLevel.P1,
        summary="节点 {instance} 出现 {alertname}，节点级资源压力会导致驱逐与响应变慢。",
        causes=["单 Pod 无 limit 抢占", "混部重负载（构建/压测）", "内存泄漏", "IO 等待（D 状态进程）"],
        checks=["kubectl top node", "kubectl top pod -A --sort-by=memory | head -15", "vmstat 1 3"],
        actions=["给大户补 request/limit", "逼近 100% 时先缩容可牺牲负载", "构建类负载拆节点或加 taint"],
        promql=[
            {"name": "节点内存使用率", "query": '1 - node_memory_MemAvailable_bytes{instance="{instance}"} / node_memory_MemTotal_bytes{instance="{instance}"}'},
            {"name": "节点 CPU 使用率", "query": '1 - avg(rate(node_cpu_seconds_total{mode="idle",instance="{instance}"}[5m]))'},
        ],
    ),
    Rule(
        id="cert-expiry",
        pattern=r"(TLSCert.*|CertificateExpir.*|KubeClientCertificate.*|IstioCertExpiring.*)",
        priority=60,
        category="入口与安全/证书",
        risk=RiskLevel.P1,
        summary="证书类告警 {alertname}：到期后所有使用该证书的域名会握手失败。",
        causes=["内部 CA 通配符证书未续期", "Secret 未更新（加载的仍是旧证书）", "kubeadm 客户端证书过期", "时间漂移"],
        checks=[
            "openssl s_client -connect <域名>:443 -servername <域名> 2>/dev/null | openssl x509 -noout -dates",
            "kubectl -n gateway get certificate,secret",
            "kubeadm certs check-expiration",
        ],
        actions=["cert-manager 场景修 Certificate 资源让其自续", "手工场景重签后 replace secret", "续期后 curl -vk 确认 notAfter"],
        promql=[{"name": "剩余秒数", "query": 'probe_ssl_earliest_cert_expiry{instance="{instance}"} - time()'}],
    ),
    Rule(
        id="istio-cert-rotate",
        pattern=r"(IstioCertRotat.*|IstioCertRotation.*)",
        priority=85,
        category="服务网格/证书轮换",
        risk=RiskLevel.P2,
        summary="istiod 证书轮换停滞：{alertname}。Istio 内部 CA 证书没能按时续期/下发，网格内 mTLS 与 sidecar 启动会逐步受影响。",
        causes=[
            "istiod 无法写 istio-ca-secret（RBAC 变更 / 集群只读）",
            "istiod 与 kube-apiserver 连接异常，secret 更新失败",
            "系统时钟漂移导致证书被判为未到轮换窗口或已过期",
            "自签 CA 被手工替换后 istiod 未重启",
        ],
        checks=[
            "kubectl -n istio-system get secret istio-ca-secret -o jsonpath='{.metadata.creationTimestamp}'",
            "kubectl -n istio-system logs deploy/istiod --tail=100 | grep -i -E 'cert|rotate|ca '",
            "kubectl -n istio-system get pod -l app=istiod",
        ],
        actions=[
            "先看 istiod 日志里 rotator 的报错（权限/连接/时钟）",
            "确认 istio-ca-secret 的更新时间是否停在几天前",
            "修好后重启 istiod 触发一次轮换，再用 istioctl proxy-config secret 验证 sidecar 拿到新证书",
        ],
    ),
    Rule(
        id="alertmanager-self",
        pattern=r"(AlertmanagerNotifyFailing|AlertmanagerDown|AlertmanagerConfigReloadFailed|AlertmanagerCluster.*)",
        priority=95,
        category="可观测性/告警链路",
        risk=RiskLevel.P1,
        summary="告警系统自身故障：{alertname}。规则在响但消息送不到人，等于没告警。",
        causes=["receiver 地址不可达", "机器人加签/IP 白名单失效", "配置语法错导致 reload 失败", "通知队列积压"],
        checks=[
            "kubectl -n monitoring logs deploy/alertmanager --tail=80",
            "kubectl -n monitoring exec deploy/alertmanager -- wget -qO- http://localhost:9093/api/v2/status",
            "逐个 curl 配置里的 webhook 地址",
        ],
        actions=["先把路由切到可用通道保证告警能出去", "修完做端到端验证（造告警→收到）", "给这条告警配独立通道避免死循环"],
        promql=[{"name": "通知失败速率", "query": "rate(alertmanager_notifications_failed_total[5m])"}],
    ),
    Rule(
        id="argocd-sync",
        pattern=r"(ArgoCD.*|Argocd.*)",
        priority=70,
        category="交付流水线/GitOps",
        risk=RiskLevel.P2,
        summary="ArgoCD 应用 {name} 触发 {alertname}：集群实际状态与 Git 期望不一致。",
        causes=["有人 kubectl 改了产生漂移（HPA 改副本最典型）", "Git 引用不存在的 tag/ConfigMap key", "webhook/CRD 校验拒绝", "仓库凭据过期"],
        checks=[
            "kubectl -n argocd get app {name} -o jsonpath='{.status.sync.status} {.status.health.status}'",
            "argocd app diff {name}",
            "kubectl -n argocd logs deploy/argocd-repo-server --tail=50",
        ],
        actions=["只有 replicas 漂移且是 HPA 所致：加 ignoreDifferences，不要硬同步", "含镜像/配置：先改 Git 再 sync"],
        promql=[{"name": "不同步应用数", "query": 'count(argocd_app_info{sync_status!="Synced"})'}],
    ),
    Rule(
        id="hpa-saturation",
        pattern=r"(KubeHpa.*|HPA.*)",
        priority=65,
        category="交付/弹性伸缩",
        risk=RiskLevel.P2,
        summary="{namespace}/{hpa} 触发 {alertname}：副本打到边界或指标不可用。",
        causes=["已达 maxReplicas（容量真不够）", "metrics-server 不可用或缺 requests", "单实例瓶颈（锁/GC/下游超时）", "与 GitOps 互相覆盖 replicas"],
        checks=["kubectl -n {namespace} get hpa {hpa}", "kubectl top pod -n {namespace}", "kubectl -n kube-system get pod -l k8s-app=metrics-server"],
        actions=["TARGETS unknown：先修 metrics-server 或补 requests", "已到 max：评估提上限并查单实例瓶颈", "GitOps 冲突：ignoreDifferences replicas"],
        promql=[
            {"name": "当前副本", "query": 'kube_horizontalpodautoscaler_status_current_replicas{namespace="{namespace}"}'},
            {"name": "期望副本", "query": 'kube_horizontalpodautoscaler_status_desired_replicas{namespace="{namespace}"}'},
        ],
    ),
    Rule(
        id="storage-volume",
        pattern=r"(Longhorn.*|KubePersistentVolume.*|KubePVC.*|Volume.*Degraded.*)",
        priority=70,
        category="平台/存储",
        risk=RiskLevel.P1,
        summary="{namespace}/{persistentvolumeclaim} 触发 {alertname}：卷健康度或容量异常。",
        causes=["副本磁盘空间不足无法重建", "节点离线导致 degraded", "卷写满或 backupstore 满", "扩容后未 resize"],
        checks=["kubectl -n {namespace} get pvc", "kubectl -n longhorn-system get volumes.longhorn.io", "kubectl -n longhorn-system get replicas.longhorn.io"],
        actions=["degraded 但业务正常：先补副本，别急重启工作负载", "空间不足：清快照/扩容，留 20% 余量"],
        promql=[
            {"name": "非健康卷", "query": 'longhorn_volume_robustness{volume!="healthy"}'},
            {"name": "节点可用存储", "query": "longhorn_node_storage_available_bytes"},
        ],
    ),
]

RULES.sort(key=lambda r: r.priority, reverse=True)


class RuleEngine:
    def match(self, alert: Alert) -> RuleVerdict:
        for rule in RULES:
            if rule.matches(alert):
                return rule.render(alert)
        noise, reason = _noise_from_annotations(alert)
        return RuleVerdict(
            matched=False,
            rule_id="default",
            category="未分类",
            risk=RiskLevel.P2 if alert.severity != "critical" else RiskLevel.P1,
            confidence=0.5,
            summary=alert.annotations.get("summary") or alert.alertname,
            causes=["未匹配到专用规则，需要模型或人工判断"],
            checks=["kubectl -n {} get events --sort-by=.lastTimestamp | tail -20".format(alert.namespace or "<ns>")],
            actions=["为该类告警补一条硬规则，或在 SKILL.md 中补充处置流程"],
            noise=noise,
            noise_reason=reason,
        )
