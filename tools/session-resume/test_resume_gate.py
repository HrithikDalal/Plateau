#!/usr/bin/env python3
"""Mock-state tests for resume_gate.py. Run: python3 -I tools/session-resume/test_resume_gate.py"""
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import resume_gate as gate  # noqa: E402

NOW = datetime(2026, 12, 18, 2, 7, tzinfo=timezone.utc)


def state(**kw):
    s = {"status": "in_progress", "deadline": (NOW + timedelta(hours=8)).isoformat(),
         "resumes_used": 0, "max_resumes": 3, "last_resume_at": None}
    s.update(kw)
    return s


class Decide(unittest.TestCase):
    def test_resumes_only_after_an_identified_limit_stop(self):
        self.assertEqual(gate.decide(state(), "usage_limit", NOW), (True, "resume 1/3"))

    def test_never_after_completion_handoff_or_user_stop(self):
        for status in ["complete", "awaiting_user", "stopped_by_user"]:
            ok, reason = gate.decide(state(status=status), "usage_limit", NOW)
            self.assertFalse(ok, status)
            self.assertEqual(reason, f"work is {status}")

    def test_ambiguous_idle_never_resumes(self):
        ok, reason = gate.decide(state(), "none", NOW)
        self.assertFalse(ok)
        self.assertIn("ambiguous", reason)
        for evidence in ["", "rate_limit", "unknown", None]:
            self.assertFalse(gate.decide(state(), evidence, NOW)[0], evidence)

    def test_unknown_or_missing_status_never_resumes(self):
        for s in [state(status="running"), state(status=None), {"deadline": NOW.isoformat()}, [], None, "x"]:
            self.assertFalse(gate.decide(s, "usage_limit", NOW)[0], s)

    def test_deadline(self):
        self.assertFalse(gate.decide(state(deadline=NOW.isoformat()), "usage_limit", NOW)[0])
        self.assertFalse(gate.decide(state(deadline=(NOW - timedelta(days=1)).isoformat()), "usage_limit", NOW)[0])

    def test_budget(self):
        self.assertFalse(gate.decide(state(resumes_used=3), "usage_limit", NOW)[0])
        self.assertTrue(gate.decide(state(resumes_used=2), "usage_limit", NOW)[0])

    def test_no_double_resume_within_45_minutes(self):
        recent = (NOW - timedelta(minutes=44)).isoformat()
        older = (NOW - timedelta(minutes=46)).isoformat()
        self.assertFalse(gate.decide(state(last_resume_at=recent), "usage_limit", NOW)[0])
        self.assertTrue(gate.decide(state(last_resume_at=older), "usage_limit", NOW)[0])

    def test_incomplete_state_never_resumes(self):
        for s in [state(deadline="tomorrow"), state(max_resumes="many"), {"status": "in_progress"}]:
            ok, reason = gate.decide(s, "usage_limit", NOW)
            self.assertFalse(ok, s)


class CommandLine(unittest.TestCase):
    def run_gate(self, contents, *args):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "state.json")
            if contents is not None:
                with open(path, "w") as f:
                    f.write(contents if isinstance(contents, str) else json.dumps(contents))
            out = io.StringIO()
            with redirect_stdout(out):
                code = gate.main(["--state", path, "--now", NOW.isoformat(), *args])
            after = open(path).read() if os.path.exists(path) else None
            return code, out.getvalue().strip(), after

    def test_commit_records_the_resume_once(self):
        code, out, after = self.run_gate(state(), "--evidence", "usage_limit", "--commit")
        self.assertEqual((code, out), (0, "RESUME"))
        saved = json.loads(after)
        self.assertEqual(saved["resumes_used"], 1)
        self.assertEqual(saved["last_resume_at"], NOW.isoformat(timespec="seconds"))
        # Fired again straight away (double fire): refused.
        code2, out2, _ = self.run_gate(saved, "--evidence", "usage_limit", "--commit")
        self.assertEqual(code2, 1)
        self.assertIn("45 minutes", out2)

    def test_no_commit_leaves_the_file_alone(self):
        original = json.dumps(state())
        code, out, after = self.run_gate(original, "--evidence", "usage_limit")
        self.assertEqual((code, out, after), (0, "RESUME", original))

    def test_refusal_never_writes(self):
        original = json.dumps(state(status="complete"))
        code, out, after = self.run_gate(original, "--evidence", "usage_limit", "--commit")
        self.assertEqual(code, 1)
        self.assertEqual(after, original)

    def test_missing_or_corrupt_file(self):
        self.assertEqual(self.run_gate(None, "--evidence", "usage_limit")[:2], (2, "NO: state unreadable"))
        self.assertEqual(self.run_gate("{not json", "--evidence", "usage_limit")[:2], (2, "NO: state unreadable"))

    def test_evidence_must_be_one_of_two_words(self):
        with self.assertRaises(SystemExit):
            with redirect_stdout(io.StringIO()), open(os.devnull, "w") as null:
                old, sys.stderr = sys.stderr, null
                try:
                    self.run_gate(state(), "--evidence", "maybe")
                finally:
                    sys.stderr = old


if __name__ == "__main__":
    unittest.main(verbosity=1)
