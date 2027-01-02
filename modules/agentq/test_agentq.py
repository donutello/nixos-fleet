"""Drives a ticket from `tk` to its merge, with a pretend model and queue: python3 -m unittest."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest

import tickets

HERE = Path(__file__).resolve().parent

# Runs its numbered step from $STEPS in the worktree, and keeps the prompt and arguments it was given.
MODEL = """#!{python}
import json, os, pathlib, subprocess, sys
folder = pathlib.Path(os.environ["STEPS"])
count = len(list(folder.glob("prompt-*")))
(folder / f"prompt-{{count}}").write_text(sys.stdin.read())
(folder / f"arguments-{{count}}").write_text(" ".join(sys.argv[1:]))
step = json.loads((folder / "steps.json").read_text())[count]
subprocess.run(["bash", "-c", step], check=True)
answer = pathlib.Path("../answer")
text = answer.read_text() if answer.exists() else f"did step {{count}}"
print(json.dumps({{"type": "text", "sessionID": f"s{{count}}", "part": {{"text": text}}}}))
"""

BOXQ = """
class Client:
    def __init__(self, project, worker): pass
    def want(self, tasks, wait): return {"api_base": "http://x", "model": "m", "pool": "local"}
    def release(self): pass
    def close(self): pass
"""


class Tickets(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.workspace = self.root / "workspace" / "proj"
        (self.workspace / ".agents").mkdir(parents=True)
        (self.workspace / ".agents" / "workspace.md").write_text("")
        (self.workspace / ".agents" / "agentq.json").write_text(json.dumps({"checks": ["true"]}))
        (self.workspace / "spec.md").write_text("# Spec\n")
        self.app = self.workspace / "app"
        self.app.mkdir()
        (self.app / "a").write_text("one\n")
        self.environment = {
            **os.environ,
            **{f"GIT_{who}_{what}": "t@t" for who in ("AUTHOR", "COMMITTER") for what in ("NAME", "EMAIL")},
            "STEPS": str(self.root / "steps"),
        }
        self.git("init", "-q", "-b", "main")
        self.git("add", ".")
        self.git("commit", "-q", "-m", "start")
        model = self.root / "model"
        model.write_text(MODEL.format(python=sys.executable))
        model.chmod(0o755)
        (self.root / "boxq.py").write_text(BOXQ)
        (self.root / "policy.json").write_text(
            json.dumps({"limits": {"providers": {"instances": {"opencode": {"binaryPath": str(model), "locked": True}}}}})
        )
        self.configuration = self.root / "config.json"
        self.configuration.write_text(
            json.dumps(
                {
                    "bash": "bash",
                    "boxqModule": str(self.root / "boxq.py"),
                    "git": "git",
                    "home": str(self.root),
                    "noticeSocket": str(self.root / "none.sock"),
                    "person": "ann",
                    "policy": str(self.root / "policy.json"),
                    "python": sys.executable,
                    "ticket": "tk",
                    "workspace": str(self.root / "workspace"),
                }
            )
        )

    def git(self, *arguments):
        return subprocess.run(
            ["git", "-C", self.app, *arguments], capture_output=True, check=True, env=self.environment, text=True
        ).stdout

    def tk(self, *arguments):
        return subprocess.run(
            ["bash", HERE.parents[1] / "pkgs" / "ticket.sh", *arguments],
            capture_output=True, check=True, cwd=self.workspace, text=True,
            env={**os.environ, "TICKETS_DIR": str(self.workspace / "tickets")},
        ).stdout.strip()

    def agentq(self, *arguments, steps=()):
        folder = self.root / "steps"
        shutil.rmtree(folder, ignore_errors=True)
        folder.mkdir()
        (folder / "steps.json").write_text(json.dumps(steps))
        workspace = [] if arguments[0] in {"run", "status"} else ["--workspace", str(self.workspace)]
        result = subprocess.run(
            [sys.executable, HERE / "agentq.py", "--config", self.configuration, *workspace, *arguments],
            capture_output=True, env=self.environment, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def ticket(self, check, touches="app:a, app:b"):
        identifier = self.tk("create", "Change it")
        path = self.workspace / "tickets" / f"{identifier}.md"
        head, _, body = path.read_text().partition("\n---\n")
        path.write_text(f"{head}\nspec: [spec.md]\ntouches: [{touches}]\ncheck: {check}\n---\n{body}")
        return identifier

    def state(self, identifier):
        document = json.loads(self.agentq("status"))[str(self.workspace)]
        return next((entry for entry in document["tickets"] if entry["id"] == identifier), None)

    def prompt(self, count):
        return (self.root / "steps" / f"prompt-{count}").read_text()

    def test_work_is_committed_reviewed_and_merged(self):
        identifier = self.ticket("grep -q two a && test -f b")
        self.agentq("run", "--once")
        self.assertFalse(self.state(identifier)["planned"])
        self.agentq("replan", identifier)
        self.agentq("run", "--once", steps=["echo two >> app/a; echo new > app/b"])
        self.assertTrue(self.state(identifier)["waiting-for-review"])
        self.assertIn("+two", self.agentq("diff", identifier))
        (self.app / "scratch").write_text("mine\n")
        self.agentq("approve", identifier)
        self.agentq("run", "--once")
        self.assertIsNone(self.state(identifier))
        self.assertEqual(self.git("show", "main:b"), "new\n")
        self.assertIn("did step 0", self.git("log", "-1", "--format=%B", "main"))
        self.assertFalse((self.workspace / "worktrees" / identifier).exists())

    def test_failed_checks_go_back_twice_and_then_to_a_new_session(self):
        identifier = self.ticket("echo wrong here; grep -q right a")
        self.agentq("replan", identifier)
        self.agentq("run", "--once", steps=["echo no >> app/a"] * 4)
        self.assertIn("wrong here", self.prompt(1))
        self.assertIn("did step 1", self.prompt(3))
        arguments = [(self.root / "steps" / f"arguments-{n}").read_text() for n in range(4)]
        self.assertEqual(["--session" in line for line in arguments], [False, True, True, False])
        state = self.state(identifier)
        self.assertTrue(state["failed"])
        self.assertEqual(state["attempts"], 4)

    def test_a_change_outside_the_touches_fails(self):
        identifier = self.ticket("true", touches="app:a")
        self.agentq("replan", identifier)
        self.agentq("run", "--once", steps=["echo x > app/c", "rm app/c; echo two >> app/a"])
        self.assertTrue(self.state(identifier)["waiting-for-review"])

    def test_a_session_that_needs_more_files_goes_back_to_the_caller(self):
        identifier = self.ticket("true", touches="app:a")
        self.agentq("replan", identifier)
        self.agentq("run", "--once", steps=["echo 'NEEDS-FILES: app:c because the bug is there' > ../answer"])
        state = self.state(identifier)
        self.assertTrue(state["failed"])
        self.assertFalse(state["waiting-for-review"])
        self.assertIn("app:c because the bug is there", (self.workspace / "tickets" / f"{identifier}.md").read_text())

    def test_a_folder_touch_overlaps_what_is_in_it(self):
        def ticket(*touches):
            return types.SimpleNamespace(touches=list(touches))

        self.assertTrue(tickets.Workspace.overlaps(ticket("app:src"), ticket("app:src/a.py")))
        self.assertTrue(tickets.Workspace.overlaps(ticket("app:src/a.py"), ticket("app:src/")))
        self.assertFalse(tickets.Workspace.overlaps(ticket("app:src"), ticket("app:src-old/a.py", "web:src")))

    def test_a_withdrawn_question_stops_its_session(self):
        questions = self.workspace / "agentq" / "questions"
        questions.mkdir(parents=True)
        request = questions / "question-1.json"
        request.write_text(
            json.dumps({"sees": ["spec.md"], "brief": "?", "answer": "text", "priority": 2, "asked": 0, "role": "r"})
        )
        started = self.root / "started"
        # The test's own helper runs the service once, which waits for the worker it spawned.
        service = threading.Thread(
            target=self.agentq, args=("run", "--once"), kwargs={"steps": [f"echo $PPID > {started}; sleep 60"]}
        )
        service.start()
        deadline = time.monotonic() + 20
        while not (started.exists() and started.read_text()) and time.monotonic() < deadline:
            time.sleep(0.1)
        request.unlink()
        service.join(20)
        self.assertFalse(service.is_alive(), "the worker went on")
        with self.assertRaises(ProcessLookupError):
            os.kill(int(started.read_text()), 0)
        self.assertFalse((questions / "question-1.result.json").exists())

    def test_a_question_cut_off_by_a_restart_goes_on_in_its_session(self):
        questions = self.workspace / "agentq" / "questions"
        questions.mkdir(parents=True)
        (questions / "question-1.json").write_text(
            json.dumps({"sees": ["spec.md"], "brief": "?", "answer": [], "priority": 2, "asked": 0, "role": "r"})
        )
        work = self.root / "workspace" / ".questions" / "question-1"
        (work / "material" / ".agentq").mkdir(parents=True)
        (work / "original").mkdir()
        (work / "material" / "notes").write_text("found so far")
        (work / "reply-1.log").write_text(json.dumps({"type": "step_start", "sessionID": "cut"}) + "\n")
        self.agentq("run", "--once", steps=["test -f notes"])
        self.assertIn("--session cut", (self.root / "steps" / "arguments-0").read_text())
        self.assertIn("cut off", self.prompt(0))
        self.assertIn("did step 0", json.loads((questions / "question-1.result.json").read_text())["answer"])

    def test_dependencies_pass_between_both_programs(self):
        first, second = self.ticket("true"), self.ticket("true")
        self.tk("dep", second, first)
        self.assertIn(f"Blockers", self.tk("show", second).replace("blockers", "Blockers"))
        self.agentq("replan", first)
        self.agentq("replan", second)
        self.agentq("run", "--once", steps=["true"])
        self.assertTrue(self.state(first)["waiting-for-review"])
        self.assertEqual(self.state(second)["attempts"], 0)
        self.agentq("approve", first)
        self.agentq("run", "--once", steps=["true"])
        self.assertIn(f"deps: [{first}]", (self.workspace / "tickets" / f"{second}.md").read_text())


class WebTools(unittest.TestCase):
    def test_a_session_gets_the_selected_web_servers_and_no_others(self):
        sys.path.insert(0, str(HERE))
        import agentq

        with tempfile.TemporaryDirectory() as folder:
            project = Path(folder)
            (project / "opencode.json").write_text(
                json.dumps(
                    {
                        "mcp": {
                            "servers": {
                                "drive-browser": {"disabled": False},
                                "search-web": {"disabled": True},
                                "propose-changes": {"disabled": False},
                            }
                        }
                    }
                )
            )
            self.assertEqual(list(agentq.web_tools(project)), ["drive-browser"])
            self.assertEqual(agentq.web_tools(project / "nowhere"), {})


if __name__ == "__main__":
    unittest.main()
