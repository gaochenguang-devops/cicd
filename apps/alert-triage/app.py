#!/usr/bin/env python3
"""告警研判服务（Alert Triage Service）

能力：
  1. 接收 Alertmanager webhook（v4 payload），立即 202，异步入队研判
  2. 规则层：skills/*.yaml 定义的研判 skill，按 alertname / labels 匹配，输出确定性结论
  3. 上下文层：调 Prometheus /api/v1/query 取 skill 声明的指标，作为证据附在结论里
  4. 模型层（可选）：本地 Ollama 增强措辞与根因推断，模型不可用时自动降级为纯规则
  5. 去重、根因窗口抑制、SQLite 落库、/metrics 自监控
  6. skill 热加载：文件变化或 POST /api/skills/reload

依赖：Python 3.9+ / PyYAML。其余全部标准库。
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import queue
import re
import sqlite3
import ssl
import sys
import threading
import time
import traceback
import urllib.error
import urllib.parse
import urllib.request
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import yaml

BASE = Path(__file__).resolve().parent
CFG_PATH = BASE / "config.yaml"


def load_dotenv() -> None:
    """把仓库根 .env 的键值注入 os.environ（不覆盖已存在的变量），供 config.yaml 里的 ${VAR} 展开。

    口令只存 .env，仓库里的 config.yaml 永远只有占位符——这与 manifests 的 render 机制保持一致。
    """
    env_file = BASE.parent.parent / ".env"
    if not env_file.exists():
        return
    try:
        for line in env_file.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            os.environ.setdefault(key.strip(), val.strip().strip('"').strip("'"))
    except Exception:  # noqa: BLE001
        pass


load_dotenv()

# --------------------------------------------------------------------------- #
# 配置
# --------------------------------------------------------------------------- #


class Config:
    def __init__(self, path: Path):
        raw = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
        self.raw = raw
        srv = raw.get("server") or {}
        self.host = srv.get("host", "0.0.0.0")
        self.port = int(srv.get("port", 8095))
        self.token = (srv.get("token") or "").strip()

        prom = raw.get("prometheus") or {}
        self.prom_url = (prom.get("url") or "").rstrip("/")
        self.prom_user = prom.get("username") or ""
        self.prom_passwords = [
            os.path.expandvars(str(p)) for p in (prom.get("password_candidates") or [])
        ]
        # 展开后仍带 ${ 说明对应变量没配（.env 缺项），直接跳过，避免拿空口令去试 401
        self.prom_passwords = [p for p in self.prom_passwords if p and "${" not in p]
        self.prom_timeout = float(prom.get("timeout", 6))
        self.prom_verify = bool(prom.get("verify_tls", False))

        llm = raw.get("ollama") or {}
        self.llm_enabled = bool(llm.get("enabled", True))
        self.llm_url = (llm.get("url") or "http://127.0.0.1:11434").rstrip("/")
        self.llm_model = llm.get("model") or "qwen2.5:7b-instruct"
        self.llm_timeout = float(llm.get("timeout", 60))
        self.llm_num_predict = int(llm.get("num_predict", 700))

        tr = raw.get("triage") or {}
        self.dedup_ttl = int(tr.get("dedup_ttl", 3600))
        self.root_window = int(tr.get("root_window_sec", 600))
        self.root_alerts = [str(x) for x in (tr.get("root_alerts") or [])]
        self.derived_alerts = [str(x) for x in (tr.get("derived_alerts") or [])]
        self.max_queue = int(tr.get("max_queue", 32))
        self.keep_days = int(tr.get("keep_days", 30))

        st = raw.get("storage") or {}
        self.db_path = BASE / (st.get("db") or "data/triage.db")
        self.jsonl_path = BASE / (st.get("jsonl") or "data/triage.jsonl")

        sk = raw.get("skills") or {}
        self.skills_dir = BASE / (sk.get("dir") or "skills")


CFG = Config(CFG_PATH)


def now_iso() -> str:
    return datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def log(msg: str) -> None:
    print(f"[{datetime.now().strftime('%H:%M:%S')}] {msg}", flush=True)


# --------------------------------------------------------------------------- #
# skill 引擎
# --------------------------------------------------------------------------- #

TPL = re.compile(r"\{\{\s*\.([A-Za-z0-9_.\-]+)\s*\}\}")


def render(value, ctx):
    """把 {{ .labels.namespace }} 这类占位符替换成告警里的值。"""
    if isinstance(value, str):
        def rep(m):
            cur = ctx
            for part in m.group(1).split("."):
                if isinstance(cur, dict) and part in cur:
                    cur = cur[part]
                else:
                    return "*"
            return str(cur)
        return TPL.sub(rep, value)
    if isinstance(value, list):
        return [render(v, ctx) for v in value]
    if isinstance(value, dict):
        return {k: render(v, ctx) for k, v in value.items()}
    return value


def _match_one(pattern, actual: str) -> bool:
    if pattern is None:
        return True
    pattern = str(pattern)
    if pattern.startswith("re:"):
        try:
            return re.fullmatch(pattern[3:], actual or "", re.I) is not None
        except re.error:
            return False
    return (actual or "") == pattern


class Skill:
    def __init__(self, path: Path, data: dict):
        self.path = path
        self.data = data
        self.id = data.get("id") or path.stem
        self.title = data.get("title") or self.id
        self.priority = int(data.get("priority", 0))
        self.match = data.get("match") or {}

    def matches(self, alert: dict) -> bool:
        m = self.match
        labels = alert.get("labels") or {}
        if not _match_one(m.get("alertname"), labels.get("alertname", "")):
            return False
        if not _match_one(m.get("severity"), labels.get("severity", "")):
            return False
        for key, want in (m.get("labels") or {}).items():
            if not _match_one(want, labels.get(key, "")):
                return False
        for key in m.get("require_labels") or []:
            if not labels.get(key):
                return False
        if m.get("annotation_contains"):
            blob = " ".join((alert.get("annotations") or {}).values())
            if str(m["annotation_contains"]).lower() not in blob.lower():
                return False
        return True

    def describe(self) -> dict:
        return {
            "id": self.id,
            "title": self.title,
            "priority": self.priority,
            "match": self.match,
            "file": str(self.path.relative_to(BASE)),
        }


class SkillStore:
    def __init__(self, directory: Path):
        self.dir = directory
        self.skills: list[Skill] = []
        self.loaded_at = 0.0
        self.mtime = 0.0
        self.errors: list[str] = []
        self.lock = threading.Lock()
        self.load()

    def _current_mtime(self) -> float:
        if not self.dir.exists():
            return 0.0
        return max((p.stat().st_mtime for p in self.dir.glob("*.y*ml")), default=0.0)

    def load(self, force: bool = False) -> dict:
        with self.lock:
            mtime = self._current_mtime()
            if not force and self.skills and mtime <= self.mtime:
                return {"reloaded": False, "count": len(self.skills)}
            skills: list[Skill] = []
            errors: list[str] = []
            for path in sorted(self.dir.glob("*.y*ml")):
                try:
                    data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
                    if not isinstance(data, dict):
                        raise ValueError("根节点必须是 mapping")
                    skills.append(Skill(path, data))
                except Exception as exc:  # noqa: BLE001
                    errors.append(f"{path.name}: {exc}")
            skills.sort(key=lambda s: s.priority, reverse=True)
            self.skills = skills
            self.errors = errors
            self.mtime = mtime
            self.loaded_at = time.time()
            log(f"skills loaded: {len(skills)} 个" + (f"，失败 {len(errors)}" if errors else ""))
            return {"reloaded": True, "count": len(skills), "errors": errors}

    def pick(self, alert: dict) -> tuple[Skill | None, list[str]]:
        hit = [s for s in self.skills if s.matches(alert)]
        if not hit:
            return None, []
        return hit[0], [s.id for s in hit[1:]]


# --------------------------------------------------------------------------- #
# Prometheus 客户端（basic auth，密码候选逐个试）
# --------------------------------------------------------------------------- #


class Prometheus:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        self.password: str | None = None
        self.ok: bool | None = None
        self.last_error = ""
        self.lock = threading.Lock()
        self.ctx = ssl.create_default_context()
        if not cfg.prom_verify:
            self.ctx.check_hostname = False
            self.ctx.verify_mode = ssl.CERT_NONE

    def _request(self, path: str, params: dict | None = None, password: str | None = None):
        url = self.cfg.prom_url + path
        if params:
            url += "?" + urllib.parse.urlencode(params)
        req = urllib.request.Request(url, headers={"Accept": "application/json"})
        if self.cfg.prom_user:
            raw = f"{self.cfg.prom_user}:{password or ''}".encode()
            import base64
            req.add_header("Authorization", "Basic " + base64.b64encode(raw).decode())
        t0 = time.time()
        with urllib.request.urlopen(req, timeout=self.cfg.prom_timeout, context=self.ctx) as resp:
            body = json.loads(resp.read().decode("utf-8"))
        return body, int((time.time() - t0) * 1000)

    def _login(self) -> None:
        if self.password is not None or not self.cfg.prom_url:
            return
        last = ""
        for cand in self.cfg.prom_passwords:
            try:
                body, _ = self._request("/api/v1/query", {"query": "vector(1)"}, cand)
                if body.get("status") == "success":
                    self.password = cand
                    self.ok = True
                    self.last_error = ""
                    log(f"prometheus auth ok (user={self.cfg.prom_user})")
                    return
                last = json.dumps(body)[:200]
            except urllib.error.HTTPError as exc:
                last = f"HTTP {exc.code}"
            except Exception as exc:  # noqa: BLE001
                last = f"{type(exc).__name__}: {exc}"
        self.ok = False
        self.last_error = last or "认证失败"
        log(f"prometheus auth failed: {self.last_error}")

    def query(self, promql: str) -> dict:
        with self.lock:
            self._login()
            if not self.cfg.prom_url:
                return {"ok": False, "error": "未配置 prometheus.url"}
            try:
                body, ms = self._request("/api/v1/query", {"query": promql}, self.password)
                data = (body.get("data") or {}).get("result") or []
                samples = []
                for series in data[:5]:
                    val = series.get("value") or [None, None]
                    samples.append(
                        {
                            "metric": series.get("metric") or {},
                            "value": val[1],
                        }
                    )
                return {"ok": True, "ms": ms, "samples": samples, "empty": not samples}
            except urllib.error.HTTPError as exc:
                self.ok = False
                if exc.code in (401, 403):
                    self.password = None
                return {"ok": False, "error": f"HTTP {exc.code}"}
            except Exception as exc:  # noqa: BLE001
                self.ok = False
                return {"ok": False, "error": f"{type(exc).__name__}: {exc}"}

    def health(self) -> dict:
        if not self.cfg.prom_url:
            return {"ok": False, "error": "未配置"}
        with self.lock:
            self._login()
        r = self.query("vector(1)")
        return {"ok": r.get("ok", False), "url": self.cfg.prom_url, "error": r.get("error", "")}


# --------------------------------------------------------------------------- #
# Ollama（可选增强）
# --------------------------------------------------------------------------- #


class Llm:
    def __init__(self, cfg: Config):
        self.cfg = cfg

    def available(self) -> tuple[bool, list[str]]:
        if not self.cfg.llm_enabled:
            return False, []
        try:
            req = urllib.request.Request(self.cfg.llm_url + "/api/tags")
            with urllib.request.urlopen(req, timeout=4) as resp:
                data = json.loads(resp.read().decode())
            names = [m.get("name", "") for m in data.get("models", [])]
            return True, names
        except Exception:  # noqa: BLE001
            return False, []

    def enhance(self, alert: dict, rule: dict) -> dict:
        if not self.cfg.llm_enabled:
            return {"used": False, "reason": "disabled"}
        prompt = (
            "你是 Kubernetes / 可观测性值班专家。下面是 Alertmanager 推送的一条告警，"
            "以及规则引擎已经给出的确定性结论。请在此基础上做研判，输出**单个 JSON 对象**，"
            "所有字符串必须是中文，不要输出 markdown 围栏。\n\n"
            f"告警：\n{json.dumps(alert, ensure_ascii=False)[:2500]}\n\n"
            f"规则结论：\n{json.dumps(rule, ensure_ascii=False)[:2500]}\n\n"
            "输出字段：\n"
            '{"summary": "一句话说清发生了什么", "root_cause": "最可能的根因（若规则已给出就补充细节）",'
            ' "next_steps": ["按顺序的可执行命令或检查项，最多4条"],'
            ' "urgency": "P1|P2|P3", "noise": true/false, "noise_reason": "判定为噪声的依据，非噪声填空字符串"}'
        )
        body = json.dumps(
            {
                "model": self.cfg.llm_model,
                "prompt": prompt,
                "stream": False,
                "format": "json",
                "options": {"temperature": 0.2, "num_predict": self.cfg.llm_num_predict},
            }
        ).encode()
        req = urllib.request.Request(
            self.cfg.llm_url + "/api/generate", data=body, headers={"Content-Type": "application/json"}
        )
        t0 = time.time()
        try:
            with urllib.request.urlopen(req, timeout=self.cfg.llm_timeout) as resp:
                payload = json.loads(resp.read().decode())
            text = (payload.get("response") or "").strip()
            text = re.sub(r"^```(?:json)?|```$", "", text, flags=re.M).strip()
            data = json.loads(text)
            return {"used": True, "model": self.cfg.llm_model, "ms": int((time.time() - t0) * 1000), "data": data}
        except Exception as exc:  # noqa: BLE001
            return {"used": False, "reason": f"{type(exc).__name__}: {exc}"}


# --------------------------------------------------------------------------- #
# 存储
# --------------------------------------------------------------------------- #


class Store:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        cfg.db_path.parent.mkdir(parents=True, exist_ok=True)
        cfg.jsonl_path.parent.mkdir(parents=True, exist_ok=True)
        self.lock = threading.Lock()
        self.db = sqlite3.connect(cfg.db_path, check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.execute(
            """
            CREATE TABLE IF NOT EXISTS alerts (
                id TEXT PRIMARY KEY,
                fingerprint TEXT,
                received_at TEXT,
                alertname TEXT,
                namespace TEXT,
                severity TEXT,
                status TEXT,
                skill TEXT,
                category TEXT,
                urgency TEXT,
                verdict TEXT,
                noise INTEGER,
                payload TEXT
            )
            """
        )
        self.db.execute("CREATE INDEX IF NOT EXISTS idx_alerts_fp ON alerts(fingerprint, received_at)")
        self.db.execute("CREATE INDEX IF NOT EXISTS idx_alerts_time ON alerts(received_at)")
        self.db.commit()

    def insert(self, rec: dict) -> None:
        with self.lock, self.db:
            self.db.execute(
                "INSERT OR REPLACE INTO alerts VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (
                    rec["id"],
                    rec["fingerprint"],
                    rec["received_at"],
                    rec.get("alertname", ""),
                    rec.get("namespace", ""),
                    rec.get("severity", ""),
                    rec.get("status", ""),
                    rec.get("skill", ""),
                    rec.get("category", ""),
                    rec.get("urgency", ""),
                    rec.get("verdict", ""),
                    1 if rec.get("noise") else 0,
                    json.dumps(rec, ensure_ascii=False),
                ),
            )
        with open(self.cfg.jsonl_path, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False) + "\n")

    def seen(self, fingerprint: str, ttl: int) -> bool:
        cutoff = datetime.fromtimestamp(time.time() - ttl, tz=timezone.utc).astimezone().isoformat()
        with self.lock:
            row = self.db.execute(
                "SELECT 1 FROM alerts WHERE fingerprint=? AND received_at>=? LIMIT 1", (fingerprint, cutoff)
            ).fetchone()
        return row is not None

    def list(self, limit: int = 20, alertname: str = "", namespace: str = "") -> list[dict]:
        sql = "SELECT payload FROM alerts WHERE 1=1"
        args: list = []
        if alertname:
            sql += " AND alertname=?"
            args.append(alertname)
        if namespace:
            sql += " AND namespace=?"
            args.append(namespace)
        sql += " ORDER BY received_at DESC LIMIT ?"
        args.append(limit)
        with self.lock:
            rows = self.db.execute(sql, args).fetchall()
        return [json.loads(r["payload"]) for r in rows]

    def get(self, alert_id: str) -> dict | None:
        with self.lock:
            row = self.db.execute("SELECT payload FROM alerts WHERE id=?", (alert_id,)).fetchone()
        return json.loads(row["payload"]) if row else None

    def count(self) -> int:
        with self.lock:
            return self.db.execute("SELECT COUNT(*) c FROM alerts").fetchone()["c"]

    def prune(self) -> int:
        cutoff = datetime.fromtimestamp(time.time() - self.cfg.keep_days * 86400, tz=timezone.utc).astimezone().isoformat()
        with self.lock, self.db:
            cur = self.db.execute("DELETE FROM alerts WHERE received_at < ?", (cutoff,))
        return cur.rowcount


# --------------------------------------------------------------------------- #
# 研判引擎
# --------------------------------------------------------------------------- #


def fingerprint_of(labels: dict) -> str:
    keys = ("alertname", "namespace", "instance", "pod", "job", "container")
    seed = "|".join(f"{k}={labels.get(k, '')}" for k in keys)
    return hashlib.sha1(seed.encode()).hexdigest()[:16]


class Engine:
    def __init__(self, cfg: Config, skills: SkillStore, prom: Prometheus, llm: Llm, store: Store):
        self.cfg = cfg
        self.skills = skills
        self.prom = prom
        self.llm = llm
        self.store = store
        self.queue: queue.Queue = queue.Queue(maxsize=cfg.max_queue)
        self.lock = threading.Lock()
        self.root_until = 0.0
        self.root_alert = ""
        self.stats = {
            "received": 0,
            "deduped": 0,
            "triaged": 0,
            "suppressed": 0,
            "dropped": 0,
            "llm_calls": 0,
            "llm_failed": 0,
            "prom_queries": 0,
        }
        self.worker = threading.Thread(target=self._loop, name="triage-worker", daemon=True)

    # ---- 生命周期 ---------------------------------------------------------- #
    def start(self) -> None:
        self.worker.start()

    def submit(self, alerts: list[dict]) -> dict:
        accepted, deduped, dropped, ids = 0, 0, 0, []
        for alert in alerts:
            labels = alert.get("labels") or {}
            fp = fingerprint_of(labels)
            alert["_fingerprint"] = fp
            self.stats["received"] += 1
            if alert.get("status") == "resolved":
                ids.append(self._build_record(alert, resolved=True)["id"])
                accepted += 1
                continue
            if self.store.seen(fp, self.cfg.dedup_ttl):
                deduped += 1
                self.stats["deduped"] += 1
                continue
            try:
                self.queue.put_nowait(alert)
                accepted += 1
            except queue.Full:
                dropped += 1
                self.stats["dropped"] += 1
        return {"accepted": accepted, "deduped": deduped, "dropped": dropped, "queued": self.queue.qsize()}

    def _loop(self) -> None:
        while True:
            alert = self.queue.get()
            try:
                rec = self.triage(alert)
                self.store.insert(rec)
                self.stats["triaged"] += 1
                log(
                    f"triaged {rec['alertname']} ns={rec['namespace']} skill={rec['skill']} "
                    f"urgency={rec['urgency']} noise={rec['noise']} skill_ms={rec['timings'].get('skill')}"
                )
            except Exception:  # noqa: BLE001
                log("triage failed:\n" + traceback.format_exc())
            finally:
                self.queue.task_done()

    # ---- 单条研判 ---------------------------------------------------------- #
    def triage(self, alert: dict) -> dict:
        labels = alert.get("labels") or {}
        alertname = labels.get("alertname", "unknown")
        t0 = time.time()

        # 根因窗口：派生告警不再走模型
        with self.lock:
            in_window = self.root_until > time.time()
            root_alert = self.root_alert

        skill, also = self.skills.pick(alert)
        rec = self._build_record(alert)
        rec["also_matched"] = also
        rec["timings"] = {"skill": int((time.time() - t0) * 1000)}

        if skill is None:
            rec.update(
                {
                    "skill": "default",
                    "category": "未分类",
                    "urgency": "P2" if labels.get("severity") == "critical" else "P3",
                    "verdict": "需人工确认",
                    "summary": (alert.get("annotations") or {}).get("summary") or alertname,
                    "likely_causes": ["该告警没有匹配到任何研判 skill，需要人工判断或补充规则"],
                    "next_checks": ["检查告警规则表达式与 annotations 是否完整"],
                    "actions": [],
                    "evidence": [],
                }
            )
        else:
            data = skill.data
            ctx = {"labels": labels, "annotations": alert.get("annotations") or {}, "alertname": alertname,
                   "severity": labels.get("severity", ""), "status": alert.get("status", "firing")}
            rec.update(
                {
                    "skill": skill.id,
                    "skill_title": skill.title,
                    "category": data.get("category", "未分类"),
                    "urgency": data.get("urgency", "P2"),
                    "verdict": data.get("verdict_hint", "真实告警"),
                    "summary": render(data.get("summary", ""), ctx),
                    "likely_causes": render(data.get("likely_causes") or [], ctx),
                    "next_checks": render(data.get("next_checks") or [], ctx),
                    "actions": render(data.get("actions") or [], ctx),
                    "noise_hints": render(data.get("noise_when") or [], ctx),
                    "evidence": [],
                }
            )
            # 上下文指标
            for q in (data.get("evidence") or {}).get("promql") or []:
                if not isinstance(q, dict):
                    continue
                promql = render(q.get("query", ""), ctx)
                res = self.prom.query(promql)
                self.stats["prom_queries"] += 1
                rec["evidence"].append(
                    {"name": q.get("name", "指标"), "query": promql, "ok": res.get("ok", False),
                     "samples": res.get("samples", []), "error": res.get("error", "")}
                )
            for cmd in (data.get("evidence") or {}).get("kubectl") or []:
                rec["next_checks"].insert(0, render(cmd, ctx))

        # 自动噪声判定
        noise, reason = self._auto_noise(alert, rec)
        rec["noise"] = noise
        rec["noise_reason"] = reason
        # 根因窗口：只有配置里声明的「派生告警」才抑制，且不标成噪声（它可能是真问题）
        if in_window and alertname in self.cfg.derived_alerts and not noise:
            rec["suppressed"] = True
            rec["suppressed_by"] = root_alert
            rec["noise_reason"] = f"根因窗口内（根因 {root_alert}），本条为派生告警，已抑制推送"
            self.stats["suppressed"] += 1

        # 模型增强（可选，失败不影响结论）；被抑制的条目省 GPU
        if not noise and not rec.get("suppressed") and self.cfg.llm_enabled:
            llm_out = self.llm.enhance(alert, {k: rec[k] for k in ("summary", "likely_causes", "next_checks", "urgency")})
            self.stats["llm_calls"] += 1
            if llm_out.get("used"):
                data = llm_out.get("data") or {}
                if data.get("summary"):
                    rec["summary"] = str(data["summary"])[:400]
                if data.get("root_cause"):
                    rec["likely_causes"] = [str(data["root_cause"])][:3] + rec["likely_causes"][:3]
                if isinstance(data.get("next_steps"), list) and data["next_steps"]:
                    rec["next_checks"] = [str(s) for s in data["next_steps"]][:4] + rec["next_checks"]
                if data.get("urgency") in ("P1", "P2", "P3"):
                    rec["urgency"] = data["urgency"]
                if data.get("noise") is True:
                    rec["noise"] = True
                    rec["noise_reason"] = str(data.get("noise_reason") or "模型判定为噪声")[:200]
                rec["llm"] = {"used": True, "model": llm_out["model"], "ms": llm_out["ms"]}
            else:
                self.stats["llm_failed"] += 1
                rec["llm"] = {"used": False, "reason": llm_out.get("reason", "")}

        # 根因窗口开启
        if not rec["noise"] and alertname in self.cfg.root_alerts:
            with self.lock:
                self.root_until = time.time() + self.cfg.root_window
                self.root_alert = alertname
            rec["opened_root_window"] = self.cfg.root_window

        rec["timings"]["total"] = int((time.time() - t0) * 1000)
        return rec

    def _auto_noise(self, alert: dict, rec: dict) -> tuple[bool, str]:
        text = json.dumps(alert.get("annotations") or {}, ensure_ascii=False).lower()
        for word in ("演练", "测试告警", "test alert", "drill", "maintenance"):
            if word in text:
                return True, f"annotations 含「{word}」，判定为演练/测试"
        return False, ""

    def _build_record(self, alert: dict, resolved: bool = False) -> dict:
        labels = alert.get("labels") or {}
        return {
            "id": uuid.uuid4().hex[:12],
            "fingerprint": alert.get("_fingerprint") or fingerprint_of(labels),
            "received_at": now_iso(),
            "status": "resolved" if resolved else alert.get("status", "firing"),
            "alertname": labels.get("alertname", "unknown"),
            "namespace": labels.get("namespace", ""),
            "instance": labels.get("instance", ""),
            "severity": labels.get("severity", ""),
            "labels": labels,
            "annotations": alert.get("annotations") or {},
            "starts_at": alert.get("startsAt", ""),
            "generator_url": alert.get("generatorURL", ""),
            "verdict": "已恢复" if resolved else "",
            "noise": False,
            "noise_reason": "已恢复通知，仅记录",
            "evidence": [],
            "timings": {},
        }


# --------------------------------------------------------------------------- #
# HTTP 层
# --------------------------------------------------------------------------- #

ENGINE: Engine | None = None
SKILLS: SkillStore | None = None
PROM: Prometheus | None = None
LLM: Llm | None = None
STORE: Store | None = None
START_TS = time.time()


class Handler(BaseHTTPRequestHandler):
    server_version = "alert-triage/1.0"

    # ---- 工具 -------------------------------------------------------------- #
    def _send(self, code: int, obj) -> None:
        body = json.dumps(obj, ensure_ascii=False, indent=2).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _send_text(self, code: int, text: str, ctype="text/plain; charset=utf-8") -> None:
        body = text.encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _auth_ok(self) -> bool:
        token = CFG.token
        if not token:
            return True
        qs = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        if (qs.get("token") or [""])[0] == token:
            return True
        header = self.headers.get("Authorization", "")
        return header == f"Bearer {token}"

    def _body(self) -> dict:
        length = int(self.headers.get("Content-Length") or 0)
        if not length:
            return {}
        raw = self.rfile.read(length)
        try:
            return json.loads(raw.decode("utf-8"))
        except Exception:  # noqa: BLE001
            return {"_raw": raw.decode("utf-8", "replace")}

    def log_message(self, fmt, *args):  # noqa: A003
        if "/healthz" in (args[0] if args else ""):
            return
        log("%s %s" % (self.address_string(), fmt % args))

    # ---- 路由 -------------------------------------------------------------- #
    def do_GET(self):  # noqa: N802
        path = urllib.parse.urlparse(self.path).path
        qs = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        if path == "/healthz":
            llm_ok, models = LLM.available() if LLM else (False, [])
            return self._send(
                200,
                {
                    "ok": True,
                    "uptime_sec": int(time.time() - START_TS),
                    "skills": {"count": len(SKILLS.skills), "errors": SKILLS.errors},
                    "prometheus": PROM.health() if PROM else {"ok": False},
                    "ollama": {"ok": llm_ok, "model": CFG.llm_model, "models": models[:8]},
                    "queue": ENGINE.queue.qsize() if ENGINE else 0,
                    "stats": ENGINE.stats if ENGINE else {},
                    "stored": STORE.count() if STORE else 0,
                },
            )
        if path == "/metrics":
            return self._metrics()
        if not self._auth_ok():
            return self._send(401, {"error": "unauthorized"})
        if path == "/api/skills":
            return self._send(200, {"count": len(SKILLS.skills), "errors": SKILLS.errors,
                                    "skills": [s.describe() for s in SKILLS.skills]})
        if path == "/api/alerts":
            limit = min(int((qs.get("limit") or ["20"])[0]), 200)
            items = STORE.list(limit, (qs.get("alertname") or [""])[0], (qs.get("namespace") or [""])[0])
            return self._send(200, {"count": len(items), "items": items})
        if path.startswith("/api/alerts/"):
            rec = STORE.get(path.rsplit("/", 1)[-1])
            return self._send(200, rec) if rec else self._send(404, {"error": "not found"})
        if path == "/":
            return self._send_text(200, "alert-triage: POST /webhook/alertmanager, GET /healthz\n")
        return self._send(404, {"error": "not found"})

    def do_POST(self):  # noqa: N802
        path = urllib.parse.urlparse(self.path).path
        if not self._auth_ok():
            return self._send(401, {"error": "unauthorized"})
        body = self._body()
        if path in ("/webhook/alertmanager", "/alert"):
            alerts = body.get("alerts")
            if not isinstance(alerts, list) or not alerts:
                return self._send(400, {"error": "payload 需要 alerts 数组（Alertmanager v4）"})
            result = ENGINE.submit(alerts)
            result["status"] = body.get("status", "firing")
            result["receiver"] = body.get("receiver", "")
            return self._send(202, result)
        if path == "/api/triage":
            # 同步研判，便于自测：body 可以是单条 alert，也可以是 AM payload
            alerts = body.get("alerts") if isinstance(body.get("alerts"), list) else [body]
            out = []
            for alert in alerts:
                labels = alert.setdefault("labels", {})
                alert.setdefault("annotations", {})
                alert["status"] = alert.get("status", "firing")
                alert["_fingerprint"] = fingerprint_of(labels)
                rec = ENGINE.triage(alert)
                STORE.insert(rec)
                out.append(rec)
            return self._send(200, {"count": len(out), "items": out})
        if path == "/api/skills/reload":
            return self._send(200, SKILLS.load(force=True))
        return self._send(404, {"error": "not found"})

    def _metrics(self) -> None:
        st = ENGINE.stats if ENGINE else {}
        lines = [
            "# HELP alert_triage_received_total Alertmanager 推来的告警条数",
            "# TYPE alert_triage_received_total counter",
            f"alert_triage_received_total {st.get('received', 0)}",
            "# TYPE alert_triage_deduped_total counter",
            f"alert_triage_deduped_total {st.get('deduped', 0)}",
            "# TYPE alert_triage_triaged_total counter",
            f"alert_triage_triaged_total {st.get('triaged', 0)}",
            "# TYPE alert_triage_suppressed_total counter",
            f"alert_triage_suppressed_total {st.get('suppressed', 0)}",
            "# TYPE alert_triage_dropped_total counter",
            f"alert_triage_dropped_total {st.get('dropped', 0)}",
            "# TYPE alert_triage_llm_calls_total counter",
            f"alert_triage_llm_calls_total {st.get('llm_calls', 0)}",
            "# TYPE alert_triage_llm_failed_total counter",
            f"alert_triage_llm_failed_total {st.get('llm_failed', 0)}",
            "# TYPE alert_triage_queue_depth gauge",
            f"alert_triage_queue_depth {ENGINE.queue.qsize() if ENGINE else 0}",
            "# TYPE alert_triage_stored_total gauge",
            f"alert_triage_stored_total {STORE.count() if STORE else 0}",
            "# TYPE alert_triage_skills gauge",
            f"alert_triage_skills {len(SKILLS.skills) if SKILLS else 0}",
        ]
        self._send_text(200, "\n".join(lines) + "\n", "text/plain; version=0.0.4; charset=utf-8")


# --------------------------------------------------------------------------- #
# 入口
# --------------------------------------------------------------------------- #


def main() -> None:
    global ENGINE, SKILLS, PROM, LLM, STORE
    parser = argparse.ArgumentParser(description="告警研判服务")
    parser.add_argument("--port", type=int, default=CFG.port)
    parser.add_argument("--host", default=CFG.host)
    args = parser.parse_args()

    SKILLS = SkillStore(CFG.skills_dir)
    PROM = Prometheus(CFG)
    LLM = Llm(CFG)
    STORE = Store(CFG)
    ENGINE = Engine(CFG, SKILLS, PROM, LLM, STORE)
    ENGINE.start()

    def janitor():
        while True:
            time.sleep(3600)
            try:
                n = STORE.prune()
                if n:
                    log(f"pruned {n} 条超过 {CFG.keep_days} 天的记录")
            except Exception:  # noqa: BLE001
                pass

    threading.Thread(target=janitor, name="janitor", daemon=True).start()

    httpd = ThreadingHTTPServer((args.host, args.port), Handler)
    httpd.daemon_threads = True
    log(f"alert-triage listening on http://{args.host}:{args.port}  skills={len(SKILLS.skills)}")
    log(f"prometheus={CFG.prom_url or '(未配置)'}  ollama={'on' if CFG.llm_enabled else 'off'} model={CFG.llm_model}")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        log("bye")
        sys.exit(0)


if __name__ == "__main__":
    os.chdir(BASE)
    main()
