#!/usr/bin/env python3
"""AIOps Gateway —— 把本机 Ollama 上的大模型接到监控告警与日志研判上。

只依赖 Python 标准库（3.9+），跑在 192.168.200.12 宿主上（systemd），端口默认 8082。

能力：
  POST /alert?token=xxx   Alertmanager webhook：去重 → 限速 → 排队 → LLM 研判（降噪/根因/下一步检查）
  POST /diagnose          日志/现象研判：{"text": "...", "question": "..."} 同步返回 JSON 结论
  GET  /alerts?limit=10   最近研判结果
  GET  /healthz           Ollama 连通性 + 队列/计数
  GET  /metrics           Prometheus 文本格式计数

配置全部走环境变量（systemd EnvironmentFile: /data/aiops/aiops.env）。
"""

import json
import logging
import os
import queue
import re
import threading
import time
import urllib.error
import urllib.request
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

LOG = logging.getLogger("aiops")

OLLAMA_URL = os.environ.get("OLLAMA_URL", "http://192.168.200.1:11434").rstrip("/")
MODEL = os.environ.get("AIOPS_MODEL", "qwen2.5:7b-instruct")
TOKEN = os.environ.get("AIOPS_TOKEN", "").strip()
PORT = int(os.environ.get("AIOPS_PORT", "8095"))
DATA_DIR = os.environ.get("AIOPS_DATA_DIR", "/data/aiops")
NUM_PREDICT = int(os.environ.get("AIOPS_NUM_PREDICT", "900"))
JSON_MODE = os.environ.get("AIOPS_JSON_MODE", "1") not in ("0", "false", "False")
LLM_TIMEOUT = int(os.environ.get("AIOPS_LLM_TIMEOUT", "180"))
RATE_LIMIT_SEC = int(os.environ.get("AIOPS_RATE_LIMIT_SEC", "15"))
DEDUP_TTL = int(os.environ.get("AIOPS_DEDUP_TTL_SEC", "3600"))
MAX_QUEUE = int(os.environ.get("AIOPS_MAX_QUEUE", "12"))
MAX_TEXT = int(os.environ.get("AIOPS_MAX_TEXT", "6000"))
TMPL_LEN = int(os.environ.get("AIOPS_TMPL_LEN", "360"))
NOTIFY_URL = os.environ.get("AIOPS_NOTIFY_URL", "").strip()

# 根因抑制：这些告警一旦确认，其派生告警在窗口内直接判为噪声，不再调用模型
ROOT_ALERTS = {x.strip() for x in os.environ.get(
    "AIOPS_ROOT_ALERTS",
    "TargetDown,BlackboxExporterDown,NodeExporterDown,KubeStateMetricsDown,KeycloakDown,GrafanaDown,PrometheusDown",
).split(",") if x.strip()}
DERIVED_ALERTS = {x.strip() for x in os.environ.get(
    "AIOPS_DERIVED_ALERTS",
    "EntryProbeFailed,TLSCertExpiringSoon,TLSCertExpiringCritical,PodNotReady,PodsNotReady,PodCrashLooping,"
    "NodeDiskUsageHigh,NodeDiskWillFillIn4h,NodeMemoryUsageHigh,NodeLoadHigh,DeploymentReplicasMismatch",
).split(",") if x.strip()}
ROOT_WINDOW_SEC = int(os.environ.get("AIOPS_ROOT_WINDOW_SEC", "600"))
ROOT_STATE = {"until": 0.0, "name": ""}
# 收到噪声告警时是否也推送（默认不推，这就是降噪）；模型故障时是否原样转发（默认开）
NOTIFY_NOISE = os.environ.get("AIOPS_NOTIFY_NOISE", "0") in ("1", "true", "True")
NOTIFY_FALLBACK = os.environ.get("AIOPS_NOTIFY_FALLBACK", "1") not in ("0", "false", "False")

REDACT_PATTERNS = [
    (re.compile(r"(?i)(password|passwd|pwd|token|secret|api[-_]?key|authorization)([\"']?\s*[=:]\s*[\"']?)([^\s\"',}]{3,})"), r"\1\2***"),
    (re.compile(r"(?i)(bearer)\s+[A-Za-z0-9._\-]{8,}"), r"\1 ***"),
    (re.compile(r"sk-[A-Za-z0-9]{10,}"), "sk-***"),
]

ALERT_SYSTEM = """你是资深 SRE，负责 K8s/Prometheus 告警研判。只依据输入信息判断，不要编造。
严格只输出一个 JSON 对象（所有字符串用中文），不要 markdown、不要代码块、不要多余解释：
{"summary":"一句话现象（<=40字）","impact":"可能影响（<=50字）","likely_causes":["最多3条，每条<=25字"],"next_checks":["最多4条可直接执行的检查，写命令或检查点"],"urgency":"P1|P2|P3","noise":true或false,"noise_reason":"<=30字"}

判定口径：
- noise=true 仅当：告警明显是已知的瞬时抖动/重复条目/已被其它告警抑制的伴生现象/演练或测试流量。
- 无法判断时 noise 给 false（宁可人工看，不要误吞）。
- urgency: P1=业务不可用或数据风险；P2=容量/性能退化但业务可用；P3=提示类。
- next_checks 必须可执行，比如 kubectl describe pod xxx -n ns / df -h / curl -s http://.../-/ready。"""

LOG_SYSTEM = """你是资深 SRE，负责日志研判。只依据给定日志判断，不要编造不存在的事实。
严格只输出一个 JSON 对象（所有字符串用中文），不要 markdown、不要代码块：
{"summary":"日志在说什么（<=50字）","root_cause":"最可能根因（<=60字，不确定就写需确认）","evidence":["引用日志里的关键行（最多3条，每条<=40字）"],"next_checks":["最多4条可执行检查"],"severity":"P1|P2|P3","fix_hint":"<=60字"}"""


def redact(text: str) -> str:
    for pat, rep in REDACT_PATTERNS:
        text = pat.sub(rep, text)
    return text


def strip_think(text: str) -> str:
    text = re.sub(r"<think(ing)?>.*?</think(ing)?>", "", text, flags=re.S | re.I)
    text = re.sub(r"^.*?<｜end▁of▁thinking｜>", "", text, flags=re.S)
    return text.strip()


def extract_json(text: str) -> dict:
    text = strip_think(text)
    # 去掉可能的 ```json 包裹
    text = re.sub(r"```(?:json)?", "", text).strip()
    # 直接解析
    try:
        obj = json.loads(text)
        if isinstance(obj, dict):
            return obj
    except Exception:
        pass
    # 抓第一个平衡的大括号块
    start = text.find("{")
    if start >= 0:
        depth = 0
        for i in range(start, len(text)):
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
                if depth == 0:
                    try:
                        obj = json.loads(text[start:i + 1])
                        if isinstance(obj, dict):
                            return obj
                    except Exception:
                        break
    return {"parse_error": True, "raw": text[:600]}


def llm_chat(system: str, user: str, num_predict: int = None, model: str = None) -> dict:
    payload = {
        "model": model or MODEL,
        "stream": False,
        "keep_alive": "30m",
        "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}],
        "options": {"temperature": 0.2, "num_predict": num_predict or NUM_PREDICT, "top_p": 0.9},
    }
    if JSON_MODE:
        payload["format"] = "json"
    req = urllib.request.Request(
        OLLAMA_URL + "/api/chat",
        data=json.dumps(payload).encode(),
        headers={"Content-Type": "application/json"},
    )
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=LLM_TIMEOUT) as resp:
        data = json.loads(resp.read().decode())
    content = data.get("message", {}).get("content", "") or ""
    eval_count = data.get("eval_count")
    # 推理型模型（deepseek-r1）可能把整个 token 预算耗在 thinking 上，content 为空：加大预算重试一次
    if not content.strip() and num_predict is None:
        budget = min(max(NUM_PREDICT * 2, 1600), 3000)
        LOG.warning("empty content (thinking exhausted), retry with num_predict=%d", budget)
        payload["options"]["num_predict"] = budget
        req = urllib.request.Request(
            OLLAMA_URL + "/api/chat",
            data=json.dumps(payload).encode(),
            headers={"Content-Type": "application/json"},
        )
        with urllib.request.urlopen(req, timeout=LLM_TIMEOUT) as resp:
            data = json.loads(resp.read().decode())
        content = data.get("message", {}).get("content", "") or ""
        eval_count = data.get("eval_count")
    return {
        "content": content,
        "eval_count": eval_count,
        "total_ms": int((time.time() - t0) * 1000),
        "model": payload["model"],
    }


def ollama_ok() -> dict:
    t0 = time.time()
    try:
        with urllib.request.urlopen(OLLAMA_URL + "/api/tags", timeout=5) as resp:
            data = json.loads(resp.read().decode())
        names = [m.get("name") for m in data.get("models", [])]
        return {"ok": True, "model": MODEL, "model_present": MODEL in names, "models": names,
                "latency_ms": int((time.time() - t0) * 1000)}
    except Exception as e:
        return {"ok": False, "error": str(e)[:120]}


STATS = {"received": 0, "deduped": 0, "dropped": 0, "triaged": 0, "failed": 0, "resolved_forwarded": 0,
         "resolved_skipped": 0, "diagnose": 0, "suppressed": 0, "llm_ms_total": 0}
LOCK = threading.Lock()
DEDUP = {}
RECENT = []
MAX_RECENT = 50
Q = queue.Queue(maxsize=MAX_QUEUE)


def bump(key, n=1):
    with LOCK:
        STATS[key] = STATS.get(key, 0) + n


def save_record(kind: str, record: dict):
    os.makedirs(DATA_DIR, exist_ok=True)
    path = os.path.join(DATA_DIR, "aiops.jsonl")
    try:
        if os.path.exists(path) and os.path.getsize(path) > 20 * 1024 * 1024:
            os.replace(path, path + ".1")
    except Exception:
        pass
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(record, ensure_ascii=False) + "\n")
    with LOCK:
        RECENT.append(record)
        del RECENT[:-MAX_RECENT]


def notify_verdict(payload: dict, verdict: dict, model: str = "", ms: int = 0):
    """把研判结论按 Alertmanager 载荷格式回推到 bridge（钉钉 dingtalk-bridge 渲染）。

    注：2026-12-14 起企业微信通道已下线，NOTIFY_URL 只应指向 dingtalk-bridge。
    默认只推 noise=false；AIOPS_NOTIFY_NOISE=1 时噪声条也推（标注为噪声）。
    """
    if not NOTIFY_URL:
        return
    first = (payload.get("alerts") or [{}])[0]
    labels = dict(first.get("labels") or {})
    name = labels.get("alertname", "未知告警")
    noise = verdict.get("noise")
    causes = "；".join([str(c) for c in (verdict.get("likely_causes") or [])[:3]]) or "-"
    checks = "\n".join(f"{i + 1}. {c}" for i, c in enumerate((verdict.get("next_checks") or [])[:4])) or "-"
    head = f"**AI 研判**（模型 `{model or MODEL}`，{ms} ms，判定：{'噪声' if noise else '真实告警'}）"
    desc = (
        f"{head}\n\n"
        f"**现象**：{verdict.get('summary', '-')}\n\n"
        f"**影响**：{verdict.get('impact', '-')}\n\n"
        f"**可能原因**：{causes}\n\n"
        f"**下一步检查**：\n{checks}\n\n"
        f"**紧急度**：{verdict.get('urgency', '-')}"
    )
    body = {
        "receiver": "aiops",
        "status": "firing",
        "alerts": [{
            "status": "firing",
            "labels": {
                "alertname": f"AI 研判：{name}",
                "severity": labels.get("severity", "warning"),
                "instance": labels.get("instance", "-"),
                "namespace": labels.get("namespace", ""),
            },
            "annotations": {"summary": str(verdict.get("summary", ""))[:200], "description": desc},
            "startsAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        }],
    }
    try:
        req = urllib.request.Request(NOTIFY_URL, data=json.dumps(body, ensure_ascii=False).encode(),
                                     headers={"Content-Type": "application/json"})
        resp = urllib.request.urlopen(req, timeout=10).read().decode()[:200]
        LOG.info("notify ok: %s", resp)
    except Exception as e:
        LOG.warning("notify failed: %s", e)


def forward_raw(payload: dict, reason: str = "llm-failed"):
    """兜底：模型超时/解析失败/队列满时，把 Alertmanager 原始载荷直接转给 bridge。

    保证「先模型后钉钉」这条链路里，模型出问题也不会丢告警。
    """
    if not NOTIFY_URL or not NOTIFY_FALLBACK:
        return
    try:
        p = dict(payload)
        p["alerts"] = payload.get("alerts", [])[:8]
        for a in p["alerts"]:
            anns = dict(a.get("annotations") or {})
            anns["ai_note"] = f"AI 研判未完成（{reason}），已原样转发"
            a["annotations"] = anns
        req = urllib.request.Request(NOTIFY_URL, data=json.dumps(p, ensure_ascii=False).encode(),
                                     headers={"Content-Type": "application/json"})
        resp = urllib.request.urlopen(req, timeout=10).read().decode()[:200]
        LOG.info("fallback forward ok (%s): %s", reason, resp)
    except Exception as e:
        LOG.warning("fallback forward failed: %s", e)


def forward_resolved(payload: dict):
    """恢复通知：不调模型，原样转给 bridge。

    Alertmanager 的 resolved 载荷里 status=resolved、alerts[*].endsAt 有值，
    bridge 会渲染成「告警已恢复」。这里只裁剪条数，不改 status/annotations。
    """
    if not NOTIFY_URL:
        return
    try:
        p = dict(payload)
        p["status"] = "resolved"
        p["alerts"] = payload.get("alerts", [])[:10]
        req = urllib.request.Request(NOTIFY_URL, data=json.dumps(p, ensure_ascii=False).encode(),
                                     headers={"Content-Type": "application/json"})
        resp = urllib.request.urlopen(req, timeout=10).read().decode()[:200]
        LOG.info("resolved forward ok: %s", resp)
    except Exception as e:
        LOG.warning("resolved forward failed: %s", e)


def build_alert_user(alert_payload: dict) -> str:
    alerts = alert_payload.get("alerts", [])[:4]
    rows = []
    for a in alerts:
        labels = a.get("labels", {})
        anns = a.get("annotations", {})
        rows.append({
            "alertname": labels.get("alertname"),
            "severity": labels.get("severity"),
            "status": a.get("status"),
            "namespace": labels.get("namespace"),
            "instance": labels.get("instance"),
            "pod": labels.get("pod"),
            "desc": (anns.get("description") or anns.get("summary") or "")[:200],
            "startsAt": a.get("startsAt"),
        })
    ctx = {
        "receiver": alert_payload.get("receiver"),
        "groupLabels": alert_payload.get("groupLabels"),
        "alert_count": len(alert_payload.get("alerts", [])),
        "alerts": rows,
        "externalURL": alert_payload.get("externalURL"),
    }
    return "以下是同一批告警（可能同源），请研判：\n" + json.dumps(ctx, ensure_ascii=False)[:TMPL_LEN * 8]


def triage_alert(job: dict):
    payload = job["payload"]
    names = [a.get("labels", {}).get("alertname") or "" for a in payload.get("alerts", [])]
    user = build_alert_user(payload)
    # 根因抑制：根因告警在窗口期内，派生告警不调模型，直接判噪声
    with LOCK:
        root_name, root_until = ROOT_STATE["name"], ROOT_STATE["until"]
    if (root_name and time.time() < root_until
            and any(n in DERIVED_ALERTS for n in names) and not any(n in ROOT_ALERTS for n in names)):
        verdict = {
            "summary": f"根因告警 {root_name} 仍在持续，本条是它的派生态",
            "impact": "随根因恢复自动消失", "likely_causes": [f"源自 {root_name}"],
            "next_checks": [f"先看 {root_name} 对应的实例，不要逐条排查本条"],
            "urgency": "P4", "noise": True,
            "noise_reason": f"根因抑制：{root_name} 窗口内（剩余 {int(root_until - time.time())}s）",
        }
        rec = {"id": job["id"], "kind": "alert", "at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
               "receiver": payload.get("receiver"), "status": payload.get("status"),
               "groupKey": payload.get("groupKey"), "firing": names[:6],
               "verdict": verdict, "llm_ms": 0, "tokens": 0, "model": "suppressed"}
        save_record("alert", rec)
        bump("suppressed")
        LOG.info("suppressed group=%s by root=%s", payload.get("groupKey"), root_name)
        return rec
    try:
        res = llm_chat(ALERT_SYSTEM, user)
        verdict = extract_json(res["content"])
        bump("llm_ms_total", res["total_ms"])
        rec = {
            "id": job["id"], "kind": "alert", "at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "receiver": payload.get("receiver"), "status": payload.get("status"),
            "groupKey": payload.get("groupKey"),
            "firing": [a.get("labels", {}).get("alertname") for a in payload.get("alerts", [])][:6],
            "verdict": verdict, "llm_ms": res["total_ms"], "tokens": res["eval_count"],
            "model": MODEL,
        }
        save_record("alert", rec)
        bump("triaged")
        LOG.info("triaged group=%s noise=%s urgency=%s ms=%s", payload.get("groupKey"),
                 verdict.get("noise"), verdict.get("urgency"), res["total_ms"])
        if verdict.get("noise") is False and any(n in ROOT_ALERTS for n in names):
            root = next(n for n in names if n in ROOT_ALERTS)
            with LOCK:
                ROOT_STATE["until"] = time.time() + ROOT_WINDOW_SEC
                ROOT_STATE["name"] = root
            LOG.info("root window opened: %s for %ss", root, ROOT_WINDOW_SEC)
        if verdict.get("noise") is False or NOTIFY_NOISE:
            notify_verdict(payload, verdict, model=res.get("model", MODEL), ms=res["total_ms"])
        elif verdict.get("parse_error"):
            forward_raw(payload, "parse-error")
        return rec
    except Exception as e:
        bump("failed")
        LOG.warning("triage failed: %s", e)
        rec = {"id": job["id"], "kind": "alert", "at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
               "error": str(e)[:200], "groupKey": payload.get("groupKey")}
        save_record("alert", rec)
        forward_raw(payload, "llm-error")
        return rec


def worker():
    last_call = 0.0
    while True:
        job = Q.get()
        wait = RATE_LIMIT_SEC - (time.time() - last_call)
        if wait > 0:
            time.sleep(wait)
        last_call = time.time()
        if job["kind"] == "alert":
            triage_alert(job)
        elif job["kind"] == "resolved":
            forward_resolved(job["payload"])
            bump("resolved_forwarded")
        Q.task_done()


def check_token(handler) -> bool:
    if not TOKEN:
        return True
    url = urlparse(handler.path)
    qs = parse_qs(url.query)
    if qs.get("token", [""])[0] == TOKEN:
        return True
    if handler.headers.get("X-AIOPS-Token", "") == TOKEN:
        return True
    return False


class Handler(BaseHTTPRequestHandler):
    server_version = "aiops-gateway/1.0"

    def log_message(self, fmt, *args):
        LOG.info("%s %s", self.address_string(), fmt % args)

    def _json(self, code: int, obj: dict):
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _body(self) -> dict:
        length = int(self.headers.get("Content-Length", "0") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            return json.loads(raw.decode() or "{}")
        except Exception:
            return {}

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/healthz":
            return self._json(200, {"ok": True, "ollama": ollama_ok(), "queue": Q.qsize(), "stats": STATS,
                                    "model": MODEL, "uptime_s": int(time.time() - START_TS)})
        if path == "/alerts":
            if not check_token(self):
                return self._json(401, {"error": "unauthorized"})
            qs = parse_qs(urlparse(self.path).query)
            limit = min(int(qs.get("limit", ["10"])[0]), MAX_RECENT)
            with LOCK:
                return self._json(200, {"items": RECENT[-limit:][::-1]})
        if path == "/metrics":
            lines = [f'aiops_{k}_total {v}' for k, v in STATS.items()]
            lines += [f"aiops_queue_depth {Q.qsize()}", f"aiops_up {1}"]
            body = ("\n".join(lines) + "\n").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == "/":
            return self._json(200, {"name": "aiops-gateway", "endpoints":
                                    ["POST /alert?token= (Alertmanager webhook)", "POST /diagnose?token=",
                                     "GET /alerts?token=&limit=10", "GET /healthz", "GET /metrics"]})
        return self._json(404, {"error": "not found"})

    def do_POST(self):
        path = urlparse(self.path).path
        if not check_token(self):
            return self._json(401, {"error": "unauthorized"})
        body = self._body()
        if path == "/alert":
            bump("received")
            alerts = body.get("alerts") or []
            if not alerts:
                return self._json(400, {"error": "no alerts"})
            resolved = [a for a in alerts if a.get("status") == "resolved"]
            firing = [a for a in alerts if a.get("status") != "resolved"]
            # 恢复通知单独入队：不研判、不参与去重，直接转给 bridge 发「已恢复」
            rjob = None
            if resolved:
                rjob = {"id": uuid.uuid4().hex[:12], "kind": "resolved",
                        "payload": {"receiver": body.get("receiver"), "status": "resolved",
                                    "groupLabels": body.get("groupLabels"),
                                    "commonLabels": body.get("commonLabels"),
                                    "externalURL": body.get("externalURL"),
                                    "alerts": resolved}}
                try:
                    Q.put_nowait(rjob)
                except queue.Full:
                    bump("dropped")
            if not firing:
                return self._json(202, {"ok": True, "queued": "resolved", "id": rjob.get("id"),
                                        "resolved": len(resolved), "dropped": Q.full()})
            fps = [a.get("fingerprint") or a.get("labels", {}).get("alertname") for a in firing]
            key = body.get("groupKey") or ",".join(sorted(str(x) for x in fps))
            now = time.time()
            with LOCK:
                last = DEDUP.get(key)
                if last and now - last < DEDUP_TTL:
                    STATS["deduped"] += 1
                    return self._json(202, {"ok": True, "deduped": True, "key": key[:80]})
                DEDUP[key] = now
                # 清理过期
                for k in [k for k, v in DEDUP.items() if now - v > DEDUP_TTL * 2]:
                    DEDUP.pop(k, None)
            job = {"id": uuid.uuid4().hex[:12], "kind": "alert", "payload": body}
            try:
                Q.put_nowait(job)
            except queue.Full:
                bump("dropped")
                return self._json(429, {"ok": False, "error": "queue full, dropped"})
            return self._json(202, {"ok": True, "queued": True, "id": job["id"], "firing": len(firing),
                                    "resolved": len(resolved)})
        if path == "/diagnose":
            text = redact(str(body.get("text", "")))[:MAX_TEXT]
            question = str(body.get("question", "请研判这段日志的根因与下一步检查"))[:200]
            if len(text) < 10:
                return self._json(400, {"error": "text too short"})
            bump("diagnose")
            try:
                res = llm_chat(LOG_SYSTEM, f"问题：{question}\n\n日志：\n{text}",
                               num_predict=int(body.get("max_tokens") or NUM_PREDICT),
                               model=str(body.get("model") or MODEL)[:80])
                verdict = extract_json(res["content"])
                rec = {"id": uuid.uuid4().hex[:12], "kind": "diagnose",
                       "at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "question": question,
                       "chars": len(text), "verdict": verdict, "llm_ms": res["total_ms"],
                       "tokens": res["eval_count"], "model": res.get("model", MODEL)}
                save_record("diagnose", rec)
                return self._json(200, rec)
            except Exception as e:
                return self._json(503, {"error": str(e)[:160]})
        return self._json(404, {"error": "not found"})


START_TS = time.time()


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    os.makedirs(DATA_DIR, exist_ok=True)
    if not TOKEN:
        LOG.warning("AIOPS_TOKEN 为空：接口无鉴权，仅建议在可信内网临时使用")
    threading.Thread(target=worker, daemon=True).start()
    LOG.info("aiops-gateway listening :%s -> ollama %s model=%s", PORT, OLLAMA_URL, MODEL)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
