"""checks.py against stand-ins for git, gh and tea: python3 test_checks.py"""
import contextlib
import io
import json
import subprocess
import sys
import unittest
from unittest import mock

import checks

LOG = "test\tRun\t2026-12-10T15:48:49.0849967Z expected 3, got 4\ntest\tRun\t2026-12-10T15:48:49.1Z ##[error]exit code 1\n" \
      "test\tPost\t2026-12-10T15:48:50.1Z Cleaning up\n"


class InTurn(list):
    """One answer after another; the last one stays."""


class Checks(unittest.TestCase):
    def play(self, remote, answers, *args):
        """Runs main with commands answered by the first key they contain."""
        def fake(command, **_):
            line = " ".join(command)
            for key, answer in {"get-url": remote, "rev-parse": "abc", "--show-current": "topic", **answers}.items():
                if key in line:
                    if isinstance(answer, InTurn):
                        answer = answer.pop(0) if len(answer) > 1 else answer[0]
                    code, answer = answer if isinstance(answer, tuple) else (0, answer)
                    text = answer if isinstance(answer, str) else json.dumps(answer)
                    return subprocess.CompletedProcess(command, code, "" if code else text, text if code else "")
            raise AssertionError(line)

        out, clock = io.StringIO(), iter(range(0, 100000, 20))
        with mock.patch("subprocess.run", fake), mock.patch("time.sleep"), mock.patch("time.monotonic", lambda: next(clock)), \
                mock.patch.object(sys, "argv", ["checks.py", *args]), contextlib.redirect_stdout(out), \
                contextlib.redirect_stderr(out):
            try:
                code = checks.main()
            except SystemExit as stopped:
                code = stopped.code
        return code, out.getvalue()

    GH = "git@github.com:o/r.git"
    FJ = "https://git.example.org/o/r.git"
    PULL = [{"number": 7, "head": {"ref": "topic", "sha": "abc"}}]

    def test_github_waits_and_shows_the_error_last(self):
        link = "https://github.com/o/r/actions/runs/1/job/22"
        code, out = self.play(self.GH, {
            "pr view": {"number": 7, "headRefOid": "abc"},
            "pr checks": InTurn([[{"name": "test", "bucket": "pending", "link": link}],
                          [{"name": "test", "bucket": "fail", "link": link}, {"name": "x", "bucket": "skipping", "link": ""}]]),
            "run view --job 22": LOG})
        self.assertEqual(code, 1)
        self.assertIn("1 passed, 1 failed", out)
        self.assertTrue(out.strip().endswith("expected 3, got 4\n##[error]exit code 1"), out)

    def test_forgejo_does_not_stop_at_the_first_failure(self):
        fail = {"context": "test", "status": "failure", "target_url": "/1"}
        code, out = self.play(self.FJ, {
            "pulls?": self.PULL,
            "/status": InTurn([{"state": "failure", "statuses": [fail, {"context": "lint", "status": "pending", "target_url": "/2"}]},
                        {"state": "failure", "statuses": [fail, {"context": "lint", "status": "success", "target_url": "/2"}]}]),
            "runs?head_sha": {"workflow_runs": [{"id": 9, "event": "push"}]},
            "runs/9/jobs": [{"id": 31, "name": "test", "status": "failure"}, {"id": 32, "name": "lint", "status": "success"}],
            "jobs/31/logs": "2026-12-23T04:33:16.2788704Z expected 3"})
        self.assertEqual(code, 1)
        self.assertIn("1 passed, 1 failed", out)
        self.assertTrue(out.strip().endswith("expected 3"), out)

    def test_passed(self):
        code, _ = self.play(self.FJ, {"pulls?": self.PULL,
                                      "/status": {"statuses": [{"context": "a", "status": "success", "target_url": ""}]}})
        self.assertEqual(code, 0)

    def test_an_unknown_state_is_not_a_pass(self):
        code, _ = self.play(self.FJ, {"pulls?": self.PULL, "runs?head_sha": {"workflow_runs": []},
                                      "/status": {"statuses": [{"context": "a", "status": "error", "target_url": ""}]}})
        self.assertEqual(code, 1)

    def test_none(self):
        code, out = self.play(self.GH, {"pr view": {"number": 7, "headRefOid": "abc"}, "pr checks": (1, "no checks reported")})
        self.assertEqual((code, "no checks" in out), (3, True))

    def test_time_up(self):
        code, out = self.play(self.GH, {"pr view": {"number": 7, "headRefOid": "other"},
                                        "pr checks": [{"name": "slow", "bucket": "pending", "link": ""}]}, "--minutes", "1")
        self.assertEqual((code, "slow" in out, "did you push" in out), (2, True, True))

    def test_its_own_trouble_is_not_a_failed_check(self):
        self.assertEqual(self.play(self.FJ, {"pulls?": []})[0], 4)
        self.assertEqual(self.play(self.GH, {"pr view": (1, "gh: could not reach github.com")})[0], 4)


if __name__ == "__main__":
    unittest.main()
