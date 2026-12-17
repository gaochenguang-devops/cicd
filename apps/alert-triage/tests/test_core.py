"""核心逻辑单测：不依赖 Redis / K8s / 模型，可离线跑。

执行：cd apps/alert-triage && python -m unittest discover -s tests -v
"""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from app.config import get_settings  # noqa: E402
from app.core.rules import RuleEngine  # noqa: E402
from app.core.state import TransientDetector  # noqa: E402
from app.llm.client import parse_json_object, to_verdict  # noqa: E402
from app.models import Alert, FeedbackIn, RiskLevel, TriageResult  # noqa: E402
from app.rag.knowledge import KnowledgeBase, tokenize  # noqa: E402
from app.skills.loader import SkillRegistry  # noqa: E402
from app.storage.db import Store  # noqa: E402


def make_alert(**labels) -> Alert:
    base = {"alertname": "TargetDown", "namespace": "istio-system", "severity": "critical", "job": "istio-mesh"}
    base.update(labels)
    return Alert(
        status="firing",
        labels=base,
        annotations={"summary": "抓取目标掉线"},
        startsAt="2026-12-17T02:00:00Z",
    )


class TestFingerprint(unittest.TestCase):
    def test_stable_and_distinct(self):
        a = make_alert(instance="10.244.150.40:15020")
        b = make_alert(instance="10.244.150.40:15020")
        c = make_alert(instance="10.244.151.9:15020")
        self.assertEqual(a.fp(), b.fp())
        self.assertNotEqual(a.fp(), c.fp())
        self.assertEqual(len(a.fp()), 20)

    def test_explicit_fingerprint_wins(self):
        a = make_alert()
        a.fingerprint = "abc123"
        self.assertEqual(a.fp(), "abc123")


class TestRules(unittest.TestCase):
    def setUp(self):
        self.engine = RuleEngine()

    def test_istio_mesh_target_down(self):
        v = self.engine.match(make_alert())
        self.assertTrue(v.matched)
        self.assertEqual(v.rule_id, "istio-sidecar-target")
        self.assertEqual(v.risk, RiskLevel.P2)
        self.assertIn("15020", v.summary)
        self.assertTrue(any("istio-proxy" in c for c in v.actions) or v.checks)

    def test_generic_target_down(self):
        v = self.engine.match(make_alert(job="node-exporter", namespace="monitoring"))
        self.assertEqual(v.rule_id, "target-down")

    def test_node_disk(self):
        v = self.engine.match(make_alert(alertname="NodeFilesystemAlmostOutOfSpace", mountpoint="/"))
        self.assertEqual(v.rule_id, "node-disk")
        self.assertEqual(v.risk, RiskLevel.P1)

    def test_drill_is_noise(self):
        a = make_alert()
        a.annotations["description"] = "这是演练触发，请忽略"
        v = self.engine.match(a)
        self.assertTrue(v.noise)
        self.assertIn("演练", v.noise_reason)

    def test_default_rule(self):
        v = self.engine.match(make_alert(alertname="SomethingWeirdHappened"))
        self.assertFalse(v.matched)
        self.assertEqual(v.rule_id, "default")
        self.assertLessEqual(v.confidence, 0.5)

    def test_istio_cert_expiring(self):
        v = self.engine.match(make_alert(alertname="IstioCertExpiringSoon", severity="critical"))
        self.assertEqual(v.rule_id, "cert-expiry")
        self.assertEqual(v.risk, RiskLevel.P1)

    def test_istio_cert_rotate_stalled(self):
        v = self.engine.match(make_alert(alertname="IstioCertRotateStalled", severity="warning"))
        self.assertEqual(v.rule_id, "istio-cert-rotate")
        self.assertEqual(v.risk, RiskLevel.P2)


class TestTransient(unittest.TestCase):
    """瞬态过滤：AM 旁路 group_wait 只有 10s，首次投递 duration 天生十几秒。

    所以 critical 必须永远免压，阈值 <=0 时必须整体关闭 —— 两条都是踩过的坑。
    """

    def _alert(self, sev: str, age_sec: int) -> Alert:
        from datetime import datetime, timedelta, timezone
        st = (datetime.now(timezone.utc) - timedelta(seconds=age_sec)).strftime("%Y-%m-%dT%H:%M:%S.%fZ")
        return Alert(labels={"alertname": "AppErrorRateHigh", "severity": sev}, startsAt=st)

    def test_critical_never_transient(self):
        d = TransientDetector(60)
        ok, dur = d.is_transient(self._alert("critical", 14))
        self.assertFalse(ok)
        self.assertIsNotNone(dur)

    def test_warning_short_is_transient(self):
        d = TransientDetector(60)
        ok, _ = d.is_transient(self._alert("warning", 14))
        self.assertTrue(ok)

    def test_zero_threshold_disables(self):
        d = TransientDetector(0)
        self.assertFalse(d.is_transient(self._alert("warning", 5))[0])
        self.assertFalse(d.is_transient(self._alert("critical", 5))[0])


class TestLlmParsing(unittest.TestCase):
    def test_fenced_json(self):
        raw = '```json\n{"summary":"x","risk":"P1","confidence":0.9}\n```'
        self.assertEqual(parse_json_object(raw)["risk"], "P1")

    def test_trailing_comma(self):
        raw = '{"summary":"x","actions":["a","b",],}'
        self.assertEqual(len(parse_json_object(raw)["actions"]), 2)

    def test_garbage(self):
        self.assertEqual(parse_json_object("模型觉得自己很棒"), {})

    def test_threshold(self):
        v = to_verdict({"summary": "s", "confidence": 0.4, "risk": "P1"}, "m", 10, 0.6)
        self.assertFalse(v.accepted)
        v2 = to_verdict({"summary": "s", "confidence": 0.8, "risk": "P1"}, "m", 10, 0.6)
        self.assertTrue(v2.accepted)
        self.assertEqual(v2.risk, RiskLevel.P1)

    def test_suppress_needs_reason(self):
        v = to_verdict({"confidence": 0.9, "suppress": True}, "m", 5, 0.6)
        self.assertFalse(v.suppress)
        v2 = to_verdict({"confidence": 0.9, "suppress": True, "suppress_reason": "压测窗口"}, "m", 5, 0.6)
        self.assertTrue(v2.suppress)


class TestKnowledge(unittest.TestCase):
    def test_load_and_search(self):
        kb = KnowledgeBase(get_settings())
        n = kb.load()
        self.assertGreater(n, 3)
        hits = kb._bm25("节点磁盘快要满了 怎么清理", 3)
        self.assertTrue(hits)
        self.assertTrue(any("node-disk" in h["source"] for h in hits))

    def test_tokenize_chinese(self):
        toks = tokenize("磁盘使用率")
        self.assertTrue(any("\u4e00" <= t[0] <= "\u9fff" for t in toks))


class TestSkills(unittest.TestCase):
    def test_load(self):
        reg = SkillRegistry(get_settings())
        # 允许手工/在线装第三方 skill，只要求内置 3 个都在
        self.assertGreaterEqual(reg.load(), 3)
        names = {s["name"] for s in reg.list()}
        for builtin in ("istio-sidecar", "k8s-alert-triage", "platform-resource"):
            self.assertIn(builtin, names)

    def test_reload_is_idempotent(self):
        reg = SkillRegistry(get_settings())
        first = reg.load()
        diff = reg.reload()
        self.assertEqual(diff["count"], first)
        self.assertEqual(diff["added"], [])

    def test_select_istio(self):
        reg = SkillRegistry(get_settings())
        reg.load()
        alert = make_alert()
        rule = RuleEngine().match(alert)
        sk = reg.select(alert, rule)
        self.assertIsNotNone(sk)
        self.assertEqual(sk.name, "istio-sidecar")

    def test_reference_read(self):
        reg = SkillRegistry(get_settings())
        reg.load()
        text = reg.read_reference("istio-sidecar", "references/sidecar-cheatsheet.md")
        self.assertIn("15020", text)


class TestStore(unittest.TestCase):
    def setUp(self):
        import tempfile

        self.tmp = tempfile.NamedTemporaryFile(suffix=".db", delete=False)
        self.store = Store(self.tmp.name)

    def test_upsert_count(self):
        res = TriageResult(id="1", fingerprint="fp1", alertname="A", namespace="ns", risk=RiskLevel.P2, summary="s")
        self.assertEqual(self.store.upsert(res), 1)
        self.assertEqual(self.store.upsert(res), 2)
        row = self.store.get("fp1")
        self.assertEqual(row["count"], 2)
        self.assertEqual(len(self.store.events("fp1")), 2)

    def test_feedback(self):
        self.store.save_feedback(FeedbackIn(fingerprint="fp1", correct=False, note="判错了"), "2026-12-17T00:00:00+08:00")
        stats = self.store.feedback_stats()
        self.assertEqual(stats["total"], 1)
        self.assertEqual(stats["accuracy"], 0.0)
        self.assertEqual(len(self.store.wrong_samples()), 1)


if __name__ == "__main__":
    unittest.main(verbosity=2)
