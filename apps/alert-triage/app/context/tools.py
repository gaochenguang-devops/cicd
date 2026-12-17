"""只读观测工具 + 工具注册表。

Skill 的落地形式：tools/tools.json 声明（OpenAI function calling schema），
本模块提供实现。风险等级三类：
- read    只读查询（Prometheus / K8s / ELK / GitOps）
- inspect 巡检（多对象汇总，只读但开销大）
- write   高危动作（必须带审批，未审批一律拒绝执行）
"""
from __future__ import annotations

import asyncio
import json
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Awaitable, Callable

import httpx

from app.config import Settings
from app.models import (
    Alert,
    ChangeItem,
    ContextBundle,
    EventItem,
    LogItem,
    MetricSeries,
    RuleVerdict,
    ToolSpec,
)


def _now() -> datetime:
    return datetime.now(timezone.utc)


class ToolError(RuntimeError):
    pass


class ToolBox:
    """所有只读工具的集合，生命周期与 app 一致。"""

    def __init__(self, cfg: Settings):
        self.cfg = cfg
        self._k8s_token: str | None = None
        self._token_mtime: float = 0
        self.specs = self._load_specs()
        self.impl: dict[str, Callable[..., Awaitable[Any]]] = {
            "prometheus_query_range": self.prometheus_query_range,
            "prometheus_query": self.prometheus_query,
            "k8s_list_events": self.k8s_list_events,
            "k8s_describe_object": self.k8s_describe_object,
            "k8s_list_pods": self.k8s_list_pods,
            "elk_search_logs": self.elk_search_logs,
            "argocd_app_status": self.argocd_app_status,
            "gitlab_recent_commits": self.gitlab_recent_commits,
            "jenkins_recent_builds": self.jenkins_recent_builds,
            "k8s_delete_pod": self.k8s_delete_pod,
            "k8s_rollout_restart": self.k8s_rollout_restart,
        }

    # ---------------- 注册表 ----------------
    def _load_specs(self) -> dict[str, ToolSpec]:
        path = Path(self.cfg.tools_file)
        if not path.exists():
            return {}
        raw = json.loads(path.read_text(encoding="utf-8"))
        items = raw.get("tools", raw if isinstance(raw, list) else [])
        specs = {}
        for item in items:
            spec = ToolSpec.model_validate(item)
            specs[spec.name] = spec
        return specs

    def schemas(self, risk: tuple[str, ...] = ("read", "inspect")) -> list[dict[str, Any]]:
        return [s.openai_schema() for s in self.specs.values() if s.risk in risk and s.name in self.impl]

    def describe(self) -> list[dict[str, Any]]:
        return [
            {
                "name": s.name,
                "risk": s.risk,
                "requires_approval": s.requires_approval,
                "description": s.description,
                "available": s.name in self.impl,
            }
            for s in self.specs.values()
        ]

    async def execute(self, name: str, args: dict[str, Any], approved: bool = False) -> Any:
        spec = self.specs.get(name)
        fn = self.impl.get(name)
        if not spec or not fn:
            raise ToolError(f"未知工具: {name}")
        if spec.requires_approval and not approved:
            raise ToolError(f"工具 {name} 属高危动作，需要人工审批后执行")
        return await fn(**args)

    # ---------------- HTTP 基础 ----------------
    async def _get(self, client: httpx.AsyncClient, url: str, **kw) -> httpx.Response:
        last: Exception | None = None
        for _ in range(2):
            try:
                return await client.get(url, **kw)
            except Exception as exc:  # noqa: BLE001
                last = exc
                await asyncio.sleep(0.4)
        raise ToolError(f"GET {url} 失败: {last}")

    def _prom_client(self) -> httpx.AsyncClient:
        return httpx.AsyncClient(
            base_url=self.cfg.prom_url,
            auth=(self.cfg.prom_user, self.cfg.prom_password),
            verify=self.cfg.prom_verify_tls,
            timeout=8.0,
        )

    def _k8s_token_value(self) -> str:
        path = Path(self.cfg.k8s_token_file)
        mtime = path.stat().st_mtime
        if self._k8s_token is None or mtime != self._token_mtime:
            self._k8s_token = path.read_text(encoding="utf-8").strip()
            self._token_mtime = mtime
        return self._k8s_token

    def _k8s_client(self) -> httpx.AsyncClient:
        return httpx.AsyncClient(
            base_url=self.cfg.k8s_api,
            headers={"Authorization": f"Bearer {self._k8s_token_value()}"},
            verify=self.cfg.k8s_ca_file,
            timeout=8.0,
        )

    # ---------------- Prometheus ----------------
    async def prometheus_query_range(
        self, query: str, minutes: int = 30, step: str = "60s", name: str = ""
    ) -> dict[str, Any]:
        end = _now()
        start = end - timedelta(minutes=minutes)
        async with self._prom_client() as client:
            resp = await self._get(
                client,
                "/api/v1/query_range",
                params={
                    "query": query,
                    "start": start.timestamp(),
                    "end": end.timestamp(),
                    "step": step,
                },
            )
        if resp.status_code != 200:
            raise ToolError(f"Prometheus {resp.status_code}: {resp.text[:200]}")
        data = resp.json().get("data", {}).get("result", [])
        if not data:
            return {"name": name or query, "query": query, "points": [], "trend": "no-data"}
        series = data[0]
        pts = [(float(t), float(v)) for t, v in series.get("values", []) if v not in ("NaN", "Inf")]
        return {
            "name": name or query,
            "query": query,
            "points": pts[-60:],
            "latest": pts[-1][1] if pts else None,
            "trend": self._trend(pts),
            "series_count": len(data),
        }

    async def prometheus_query(self, query: str) -> dict[str, Any]:
        async with self._prom_client() as client:
            resp = await self._get(client, "/api/v1/query", params={"query": query})
        if resp.status_code != 200:
            raise ToolError(f"Prometheus {resp.status_code}: {resp.text[:200]}")
        result = resp.json().get("data", {}).get("result", [])
        return {"query": query, "count": len(result), "result": result[:20]}

    @staticmethod
    def _trend(points: list[tuple[float, float]]) -> str:
        if len(points) < 3:
            return "flat"
        vals = [v for _, v in points]
        head = sum(vals[: max(1, len(vals) // 3)]) / max(1, len(vals) // 3)
        tail = sum(vals[-max(1, len(vals) // 3):]) / max(1, len(vals) // 3)
        peak = max(vals)
        if peak > 0 and peak > 2.5 * (sum(vals) / len(vals)):
            return "spike"
        if head == 0 and tail == 0:
            return "flat"
        delta = (tail - head) / (abs(head) + 1e-9)
        if delta > 0.15:
            return "rising"
        if delta < -0.15:
            return "falling"
        return "flat"

    # ---------------- Kubernetes ----------------
    async def k8s_list_events(
        self, namespace: str = "", minutes: int = 30, involve: str = "", limit: int = 20
    ) -> list[dict[str, Any]]:
        since = _now() - timedelta(minutes=minutes)
        path = f"/api/v1/namespaces/{namespace}/events" if namespace else "/api/v1/events"
        async with self._k8s_client() as client:
            resp = await self._get(client, path, params={"limit": 500})
        if resp.status_code != 200:
            raise ToolError(f"K8s {resp.status_code}: {resp.text[:160]}")
        items = resp.json().get("items", [])
        out = []
        for it in items:
            ts = (
                it.get("eventTime")
                or it.get("lastTimestamp")
                or it.get("metadata", {}).get("creationTimestamp", "")
            )
            try:
                dt = datetime.fromisoformat(ts.replace("Z", "+00:00"))
            except Exception:  # noqa: BLE001
                continue
            if dt < since:
                continue
            obj = it.get("involvedObject", {})
            name = obj.get("name", "")
            if involve and involve not in name:
                continue
            out.append(
                {
                    "ts": dt.isoformat(timespec="seconds"),
                    "type": it.get("type", ""),
                    "reason": it.get("reason", ""),
                    "object": f"{obj.get('kind','')}/{name}",
                    "message": (it.get("message") or "")[:300],
                    "count": it.get("count", 1),
                }
            )
        out.sort(key=lambda x: x["ts"], reverse=True)
        return out[:limit]

    async def k8s_list_pods(self, namespace: str = "", label: str = "", limit: int = 20) -> list[dict[str, Any]]:
        path = f"/api/v1/namespaces/{namespace}/pods" if namespace else "/api/v1/pods"
        params: dict[str, Any] = {"limit": 200}
        if label:
            params["labelSelector"] = label
        async with self._k8s_client() as client:
            resp = await self._get(client, path, params=params)
        if resp.status_code != 200:
            raise ToolError(f"K8s {resp.status_code}: {resp.text[:160]}")
        out = []
        for p in resp.json().get("items", []):
            meta, status = p.get("metadata", {}), p.get("status", {})
            cs = status.get("containerStatuses", []) or []
            restarts = sum(c.get("restartCount", 0) for c in cs)
            ready_n = sum(1 for c in cs if c.get("ready"))
            out.append(
                {
                    "namespace": meta.get("namespace"),
                    "pod": meta.get("name"),
                    "phase": status.get("phase"),
                    "node": p.get("spec", {}).get("nodeName"),
                    "restarts": restarts,
                    "ready": f"{ready_n}/{len(cs)}",
                    "pod_ip": status.get("podIP") or "",
                    "start_time": status.get("startTime"),
                    "reason": status.get("reason") or "",
                }
            )
        out.sort(key=lambda x: (x["phase"] != "Running", -x["restarts"]))
        return out[:limit]

    async def k8s_describe_object(self, kind: str, namespace: str, name: str) -> dict[str, Any]:
        kind_path = {
            "pod": "pods",
            "deployment": "deployments",
            "statefulset": "statefulsets",
            "daemonset": "daemonsets",
            "service": "services",
            "endpoints": "endpoints",
        }.get(kind.lower())
        if not kind_path:
            raise ToolError(f"不支持的 kind: {kind}")
        group = "" if kind_path in ("pods", "services", "endpoints") else "/apis/apps/v1"
        path = f"{group}/namespaces/{namespace}/{kind_path}/{name}" if group else f"/api/v1/namespaces/{namespace}/{kind_path}/{name}"
        async with self._k8s_client() as client:
            resp = await self._get(client, path)
        if resp.status_code != 200:
            raise ToolError(f"K8s {resp.status_code}: {resp.text[:160]}")
        obj = resp.json()
        status = obj.get("status", {})
        meta = obj.get("metadata", {})
        containers = []
        for cs in status.get("containerStatuses", []) or []:
            containers.append(
                {
                    "name": cs.get("name"),
                    "ready": cs.get("ready"),
                    "restarts": cs.get("restartCount"),
                    "state": list((cs.get("state") or {}).keys()),
                    "last_reason": ((cs.get("lastState") or {}).get("terminated") or {}).get("reason"),
                }
            )
        return {
            "kind": kind,
            "name": name,
            "namespace": namespace,
            "labels": meta.get("labels", {}),
            "phase": status.get("phase"),
            "conditions": [
                {"type": c.get("type"), "status": c.get("status"), "reason": c.get("reason")}
                for c in (status.get("conditions") or [])
            ][:8],
            "containers": containers,
            "ready_replicas": status.get("readyReplicas"),
            "replicas": status.get("replicas"),
        }

    # ---------------- ELK ----------------
    async def elk_search_logs(
        self, query: str = "", namespace: str = "", minutes: int = 30, size: int = 20
    ) -> list[dict[str, Any]]:
        since = _now() - timedelta(minutes=minutes)
        clauses: list[dict[str, Any]] = [{"range": {"@timestamp": {"gte": since.isoformat()}}}]
        if namespace:
            # 实测本环境 kubernetes.namespace 本身就是 keyword，没有 .keyword 子字段
            clauses.append({"term": {"kubernetes.namespace": namespace}})
        body: dict[str, Any] = {
            "size": size,
            "sort": [{"@timestamp": {"order": "desc"}}],
            "query": {"bool": {"filter": clauses}},
        }
        if query:
            body["query"]["bool"]["must"] = [{"query_string": {"query": query, "lenient": True}}]
        auth = (self.cfg.elk_user, self.cfg.elk_password) if self.cfg.elk_user else None
        try:
            async with httpx.AsyncClient(base_url=self.cfg.elk_url, timeout=8.0, auth=auth) as client:
                resp = await client.post(f"/{self.cfg.elk_index}/_search", json=body)
            if resp.status_code != 200:
                # 字段名不同时降级：只按时间过滤，客户端再筛关键字
                body["query"] = {"bool": {"filter": [{"range": {"@timestamp": {"gte": since.isoformat()}}}]}}
                async with httpx.AsyncClient(base_url=self.cfg.elk_url, timeout=8.0, auth=auth) as client2:
                    resp = await client2.post(f"/{self.cfg.elk_index}/_search", json=body)
                if resp.status_code != 200:
                    raise ToolError(f"ES {resp.status_code}: {resp.text[:200]}")
        except ToolError:
            raise
        except Exception as exc:  # noqa: BLE001
            raise ToolError(f"ES 请求失败: {str(exc)[:160]}") from exc
        hits = resp.json().get("hits", {}).get("hits", [])
        if not hits and query:
            # 关键字没命中时退回「时间窗 + 命名空间」取最近几条，让模型至少能看到现场
            body["query"] = {"bool": {"filter": clauses}}
            async with httpx.AsyncClient(base_url=self.cfg.elk_url, timeout=8.0, auth=auth) as client3:
                resp2 = await client3.post(f"/{self.cfg.elk_index}/_search", json=body)
            if resp2.status_code == 200:
                hits = resp2.json().get("hits", {}).get("hits", [])
        out = []
        for h in hits:
            src = h.get("_source", {})
            msg = src.get("message") or src.get("log") or json.dumps(src, ensure_ascii=False)[:300]
            out.append(
                {
                    "ts": src.get("@timestamp", h.get("_id", ""))[:19],
                    "namespace": (src.get("kubernetes") or {}).get("namespace", ""),
                    "pod": (src.get("kubernetes") or {}).get("pod", {}).get("name", "")
                    if isinstance((src.get("kubernetes") or {}).get("pod"), dict)
                    else "",
                    "level": src.get("level") or src.get("log_level") or "",
                    "message": str(msg)[:400],
                }
            )
        return out

    # ---------------- 变更源 ----------------
    async def argocd_app_status(self, app: str = "") -> list[dict[str, Any]]:
        if not self.cfg.argocd_password:
            raise ToolError("ArgoCD 凭据缺失")
        async with httpx.AsyncClient(base_url=self.cfg.argocd_url, verify=False, timeout=8.0) as client:
            sess = await client.post(
                "/api/v1/session",
                json={"username": self.cfg.argocd_user, "password": self.cfg.argocd_password},
            )
            if sess.status_code != 200:
                raise ToolError(f"ArgoCD 登录失败 {sess.status_code}")
            token = sess.json().get("token", "")
            resp = await client.get(
                "/api/v1/applications", headers={"Authorization": f"Bearer {token}"}, params={"projects": "default"}
            )
        if resp.status_code != 200:
            raise ToolError(f"ArgoCD {resp.status_code}")
        out = []
        for a in resp.json().get("items", []):
            name = a.get("metadata", {}).get("name", "")
            if app and app not in name:
                continue
            st = a.get("status", {})
            out.append(
                {
                    "app": name,
                    "sync": st.get("sync", {}).get("status"),
                    "health": st.get("health", {}).get("status"),
                    "revision": (st.get("sync", {}).get("revision") or "")[:8],
                    "operation": (st.get("operationState", {}) or {}).get("phase"),
                    "finished_at": (st.get("operationState", {}) or {}).get("finishedAt", ""),
                    "dest": ((a.get("spec") or {}).get("destination") or {}).get("namespace", ""),
                }
            )
        return out

    async def gitlab_recent_commits(self, project: str = "", minutes: int = 180, limit: int = 10) -> list[dict[str, Any]]:
        if not self.cfg.gitlab_token:
            raise ToolError("GitLab token 缺失")
        since = (_now() - timedelta(minutes=minutes)).isoformat()
        async with httpx.AsyncClient(
            base_url=self.cfg.gitlab_url, headers={"PRIVATE-TOKEN": self.cfg.gitlab_token}, verify=False, timeout=8.0
        ) as client:
            if project:
                path = f"/api/v4/projects/{httpx.URL(project).path.split('/api/v4/projects/')[-1]}/repository/commits"
            else:
                path = "/api/v4/projects"
            resp = await self._get(client, path, params={"since": since, "per_page": limit, "all": True})
        if resp.status_code != 200:
            raise ToolError(f"GitLab {resp.status_code}")
        data = resp.json()
        if not project:
            return [{"project": p.get("path_with_namespace")} for p in data[:limit]]
        return [
            {"sha": c.get("short_id"), "title": c.get("title"), "author": c.get("author_name"), "ts": c.get("created_at")}
            for c in data
        ]

    async def jenkins_recent_builds(self, job: str = "", limit: int = 5) -> list[dict[str, Any]]:
        if not self.cfg.jenkins_user or not self.cfg.jenkins_token:
            raise ToolError("Jenkins 凭据缺失")
        auth = (self.cfg.jenkins_user, self.cfg.jenkins_token)
        path = f"/job/{job}/api/json?tree=builds[number,result,timestamp,fullDisplayName]{{0,{limit}}}"
        async with httpx.AsyncClient(base_url=self.cfg.jenkins_url, auth=auth, verify=False, timeout=8.0) as client:
            resp = await self._get(client, path)
        if resp.status_code != 200:
            raise ToolError(f"Jenkins {resp.status_code}")
        out = []
        for b in resp.json().get("builds", []):
            ts = datetime.fromtimestamp(b.get("timestamp", 0) / 1000, tz=timezone.utc).isoformat(timespec="seconds")
            out.append({"job": job, "number": b.get("number"), "result": b.get("result"), "ts": ts})
        return out

    # ---------------- 高危动作（必须审批） ----------------
    async def k8s_delete_pod(self, namespace: str, pod: str) -> dict[str, Any]:
        async with self._k8s_client() as client:
            resp = await client.delete(f"/api/v1/namespaces/{namespace}/pods/{pod}")
        return {"status_code": resp.status_code, "action": f"delete pod {namespace}/{pod}"}

    async def k8s_rollout_restart(self, namespace: str, deployment: str) -> dict[str, Any]:
        patch = {
            "spec": {
                "template": {
                    "metadata": {
                        "annotations": {"kubectl.kubernetes.io/restartedAt": _now().isoformat()}
                    }
                }
            }
        }
        async with self._k8s_client() as client:
            resp = await client.patch(
                f"/apis/apps/v1/namespaces/{namespace}/deployments/{deployment}",
                json=patch,
                headers={"Content-Type": "application/strategic-merge-patch+json"},
            )
        return {"status_code": resp.status_code, "action": f"restart deployment {namespace}/{deployment}"}


class ContextCollector:
    """按告警拉取取证上下文。任何一路失败都记入 unavailable，绝不编造。"""

    def __init__(self, cfg: Settings, toolbox: ToolBox):
        self.cfg = cfg
        self.tb = toolbox

    async def collect(self, alert: Alert, rule: RuleVerdict) -> ContextBundle:
        end = _now()
        start = end - timedelta(minutes=self.cfg.ctx_lookback_min)
        bundle = ContextBundle(
            window={"start": start.isoformat(timespec="seconds"), "end": end.isoformat(timespec="seconds")}
        )

        async def metric_task():
            for q in rule.promql[:3]:
                try:
                    res = await self.tb.prometheus_query_range(
                        q["query"], minutes=self.cfg.ctx_lookback_min, name=q.get("name", "")
                    )
                    bundle.metrics.append(
                        MetricSeries(
                            name=res.get("name", ""),
                            query=q["query"],
                            points=res.get("points", []),
                            trend=res.get("trend", ""),
                            latest=res.get("latest"),
                        )
                    )
                except Exception as exc:  # noqa: BLE001
                    bundle.metrics.append(MetricSeries(name=q.get("name", ""), query=q["query"], error=str(exc)))
            if rule.promql:
                await self._mark_if_all_failed("prometheus", bundle)

        async def event_task():
            try:
                events = await self.tb.k8s_list_events(
                    namespace=alert.namespace, minutes=self.cfg.ctx_lookback_min,
                    involve=alert.labels.get("pod", ""), limit=self.cfg.ctx_max_events,
                )
                bundle.events = [EventItem(**e) for e in events]
            except Exception as exc:  # noqa: BLE001
                bundle.unavailable.append(f"k8s-events: {exc}")

        async def log_task():
            try:
                q = rule.log_query or (alert.annotations.get("summary", "") or alert.alertname)
                logs = await self.tb.elk_search_logs(
                    query=q, namespace=alert.namespace, minutes=self.cfg.ctx_lookback_min,
                    size=self.cfg.ctx_max_logs,
                )
                bundle.logs = [LogItem(**lg) for lg in logs]
            except Exception as exc:  # noqa: BLE001
                bundle.unavailable.append(f"elk: {exc}")

        async def pod_task():
            if not alert.namespace:
                return
            try:
                pods = await self.tb.k8s_list_pods(namespace=alert.namespace, limit=60)
                # 只保留告警对象自己的 Pod：整份 Pod 列表会把模型带跑（14B 实测挑错对象）
                target = alert.labels.get("pod", "")
                inst_ip = (alert.labels.get("instance") or "").split(":")[0]
                if target:
                    keep = [p for p in pods if p["pod"] == target] or [p for p in pods if target in p["pod"]]
                elif inst_ip:
                    keep = [p for p in pods if p.get("pod_ip") == inst_ip]
                else:
                    keep = []
                if keep:
                    bundle.pods = keep[:3]
                else:
                    bundle.pods = pods[:5]
                    bundle.notes.append(
                        f"未精确匹配到 {target or inst_ip or '告警对象'} 的 Pod，以下为 {alert.namespace} 内的样本，不作为结论主体"
                    )
            except Exception as exc:  # noqa: BLE001
                bundle.unavailable.append(f"k8s-pods: {exc}")

        async def change_task():
            # 只有发布类告警才注入全量变更；其他告警只留「同命名空间」的发布记录。
            # 否则模型很容易把无关应用的同步成功记录当成告警主体（14B 实测踩过）。
            name = (alert.alertname or "").upper()
            release_like = any(k in name for k in ("SYNC", "DEPLOY", "RELEASE", "ROLLOUT", "APPLICATION"))
            try:
                apps = await self.tb.argocd_app_status(app="")
                kept = 0
                for a in apps:
                    if not release_like and alert.namespace and a.get("dest") != alert.namespace:
                        continue
                    if not a.get("finished_at"):
                        continue
                    bundle.changes.append(
                        ChangeItem(
                            source="argocd",
                            ts=a.get("finished_at", "")[:19],
                            title=f"{a['app']} {a.get('operation') or ''} {a.get('sync')}",
                            detail=f"revision={a.get('revision')} health={a.get('health')} dest={a.get('dest') or '-'}",
                        )
                    )
                    kept += 1
                    if kept >= 5:
                        break
                if kept == 0:
                    bundle.unavailable.append(
                        f"argocd: 最近无与 {alert.namespace or '该对象'} 关联的发布记录（无关应用已过滤）"
                    )
            except Exception as exc:  # noqa: BLE001
                bundle.unavailable.append(f"argocd: {exc}")
            if not self.cfg.gitlab_token:
                bundle.unavailable.append("gitlab: 未配置 token")
            if not self.cfg.jenkins_token:
                bundle.unavailable.append("jenkins: 未配置 token")

        await asyncio.gather(
            metric_task(), event_task(), log_task(), pod_task(), change_task(), return_exceptions=True
        )
        if bundle.unavailable:
            bundle.notes.append("以下数据源未取到，研判时不得臆测其内容：" + "; ".join(bundle.unavailable))
        return bundle

    @staticmethod
    async def _mark_if_all_failed(source: str, bundle: ContextBundle) -> None:
        if bundle.metrics and all(m.error for m in bundle.metrics):
            bundle.unavailable.append(f"{source}: 全部查询失败（{bundle.metrics[0].error[:120]}）")
