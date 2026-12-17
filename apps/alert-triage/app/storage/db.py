"""本地持久化（SQLite）：告警研判结果、状态事件、人工反馈。

fingerprint 是主键：同一对象反复触发只更新一行，并累加 count，天然形成告警历史。
跨天排查要看「这次和上次是否同一对象、判得是否一致」，所以事件流单独存。
"""
from __future__ import annotations

import json
import sqlite3
import threading
from pathlib import Path
from typing import Any

from app.models import FeedbackIn, TriageResult

SCHEMA = """
CREATE TABLE IF NOT EXISTS alerts (
    fingerprint   TEXT PRIMARY KEY,
    alertname     TEXT,
    namespace     TEXT,
    instance      TEXT,
    severity      TEXT,
    risk          TEXT,
    category      TEXT,
    status        TEXT,
    summary       TEXT,
    root_cause    TEXT,
    confidence    REAL,
    confidence_source TEXT,
    noise         INTEGER DEFAULT 0,
    suppressed    INTEGER DEFAULT 0,
    count         INTEGER DEFAULT 1,
    first_seen    TEXT,
    last_seen     TEXT,
    result_json   TEXT
);
CREATE TABLE IF NOT EXISTS events (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    fingerprint TEXT,
    ts          TEXT,
    kind        TEXT,
    detail      TEXT
);
CREATE INDEX IF NOT EXISTS idx_events_fp ON events(fingerprint, ts);
CREATE TABLE IF NOT EXISTS feedback (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    fingerprint TEXT,
    correct     INTEGER,
    expected_risk TEXT,
    expected_noise INTEGER,
    note        TEXT,
    reviewer    TEXT,
    created_at  TEXT
);
CREATE INDEX IF NOT EXISTS idx_feedback_fp ON feedback(fingerprint);
"""


class Store:
    def __init__(self, path: str):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.Lock()
        self._init()

    def _conn(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.path, timeout=10)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL")
        return conn

    def _init(self) -> None:
        with self._lock, self._conn() as conn:
            conn.executescript(SCHEMA)

    # ---------------- 写 ----------------
    def upsert(self, res: TriageResult) -> int:
        now = res.received_at
        with self._lock, self._conn() as conn:
            row = conn.execute("SELECT count, first_seen FROM alerts WHERE fingerprint=?", (res.fingerprint,)).fetchone()
            count = (row["count"] + 1) if row else 1
            first_seen = row["first_seen"] if row else now
            conn.execute(
                """INSERT INTO alerts (fingerprint,alertname,namespace,instance,severity,risk,category,status,
                        summary,root_cause,confidence,confidence_source,noise,suppressed,count,first_seen,last_seen,result_json)
                   VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                   ON CONFLICT(fingerprint) DO UPDATE SET
                        risk=excluded.risk, category=excluded.category, status=excluded.status,
                        summary=excluded.summary, root_cause=excluded.root_cause,
                        confidence=excluded.confidence, confidence_source=excluded.confidence_source,
                        noise=excluded.noise, suppressed=excluded.suppressed, count=excluded.count,
                        last_seen=excluded.last_seen, result_json=excluded.result_json""",
                (
                    res.fingerprint, res.alertname, res.namespace, res.instance, res.severity,
                    str(res.risk), res.category, res.status, res.summary, res.root_cause,
                    res.confidence, res.confidence_source, int(res.noise), int(res.suppressed),
                    count, first_seen, now, res.model_dump_json(),
                ),
            )
            conn.execute(
                "INSERT INTO events (fingerprint, ts, kind, detail) VALUES (?,?,?,?)",
                (res.fingerprint, now, "triage", json.dumps(res.brief(), ensure_ascii=False)),
            )
            return count

    def update_result(self, res: TriageResult) -> None:
        """推送完成后刷新结论快照（不改 count，不动 first_seen）。"""
        with self._lock, self._conn() as conn:
            conn.execute(
                """UPDATE alerts SET result_json=?, risk=?, confidence=?, confidence_source=?,
                          noise=?, suppressed=?, summary=?, root_cause=?, last_seen=? WHERE fingerprint=?""",
                (
                    res.model_dump_json(), getattr(res.risk, "value", res.risk), res.confidence,
                    res.confidence_source, int(res.noise), int(res.suppressed), res.summary,
                    res.root_cause, res.received_at, res.fingerprint,
                ),
            )

    def add_event(self, fp: str, ts: str, kind: str, detail: str) -> None:
        with self._lock, self._conn() as conn:
            conn.execute(
                "INSERT INTO events (fingerprint, ts, kind, detail) VALUES (?,?,?,?)", (fp, ts, kind, detail)
            )

    def save_feedback(self, fb: FeedbackIn, created_at: str) -> None:
        with self._lock, self._conn() as conn:
            conn.execute(
                """INSERT INTO feedback (fingerprint, correct, expected_risk, expected_noise, note, reviewer, created_at)
                   VALUES (?,?,?,?,?,?,?)""",
                (
                    fb.fingerprint, int(fb.correct), getattr(fb.expected_risk, "value", fb.expected_risk) or "",
                    -1 if fb.expected_noise is None else int(fb.expected_noise), fb.note, fb.reviewer, created_at,
                ),
            )

    # ---------------- 读 ----------------
    def get(self, fp: str) -> dict[str, Any] | None:
        with self._lock, self._conn() as conn:
            row = conn.execute("SELECT * FROM alerts WHERE fingerprint=?", (fp,)).fetchone()
        return dict(row) if row else None

    def list(self, limit: int = 50, risk: str = "", namespace: str = "", noise: str = "") -> list[dict[str, Any]]:
        sql = "SELECT fingerprint,alertname,namespace,risk,category,status,summary,confidence,noise,suppressed,count,first_seen,last_seen FROM alerts WHERE 1=1"
        args: list[Any] = []
        if risk:
            sql += " AND risk=?"
            args.append(risk)
        if namespace:
            sql += " AND namespace=?"
            args.append(namespace)
        if noise in ("0", "1"):
            sql += " AND noise=?"
            args.append(int(noise))
        sql += " ORDER BY last_seen DESC LIMIT ?"
        args.append(limit)
        with self._lock, self._conn() as conn:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]

    def events(self, fp: str, limit: int = 30) -> list[dict[str, Any]]:
        with self._lock, self._conn() as conn:
            rows = conn.execute(
                "SELECT ts, kind, detail FROM events WHERE fingerprint=? ORDER BY id DESC LIMIT ?", (fp, limit)
            ).fetchall()
        return [dict(r) for r in rows]

    def feedback_stats(self) -> dict[str, Any]:
        with self._lock, self._conn() as conn:
            total = conn.execute("SELECT COUNT(*) c FROM feedback").fetchone()["c"]
            wrong = conn.execute("SELECT COUNT(*) c FROM feedback WHERE correct=0").fetchone()["c"]
        return {
            "total": total,
            "wrong": wrong,
            "accuracy": round((total - wrong) / total, 3) if total else None,
        }

    def wrong_samples(self, limit: int = 100) -> list[dict[str, Any]]:
        """错误样本：用于人工回填 few-shot 或补知识库。"""
        with self._lock, self._conn() as conn:
            rows = conn.execute(
                """SELECT f.fingerprint, f.expected_risk, f.expected_noise, f.note, f.created_at,
                          a.alertname, a.namespace, a.risk AS judged_risk, a.summary, a.result_json
                   FROM feedback f LEFT JOIN alerts a ON a.fingerprint=f.fingerprint
                   WHERE f.correct=0 ORDER BY f.id DESC LIMIT ?""",
                (limit,),
            ).fetchall()
        return [dict(r) for r in rows]
