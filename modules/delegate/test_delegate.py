"""Drives delegate and agentq together, with a pretend model and queue: python3 -m unittest, with PyYAML."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest

HERE = Path(__file__).resolve().parent

# Prints its numbered reply from $REPLIES, as opencode does, and keeps the prompt it was given.
MODEL = """#!{python}
import json, os, pathlib, sys
folder = pathlib.Path(os.environ["REPLIES"])
count = len(list(folder.glob("prompt-*")))
(folder / f"prompt-{{count}}").write_text(sys.stdin.read())
(folder / f"saw-{{count}}").write_text("\\n".join(sorted(str(p) for p in pathlib.Path(".").rglob("*") if p.is_file())))
reply = json.loads((folder / "replies.json").read_text())[count]
print(json.dumps({{"type": "tool", "sessionID": "s1", "output": "connection reset, truncated"}}))
print(json.dumps({{"type": "text", "sessionID": "s1", "part": {{"text": "Let me look."}}}}))
print(json.dumps({{"type": "text", "sessionID": "s1", "part": {{"text": reply}}}}))
"""

BOXQ = """
class Client:
    def __init__(self, project, worker): pass
    def want(self, tasks, wait): return {"api_base": "http://x", "model": "m", "pool": "local"}
    def release(self): pass
    def close(self): pass
"""


class Delegate(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        self.workspace = self.root / "workspace" / "proj"
        (self.workspace / ".agents").mkdir(parents=True)
        (self.workspace / ".agents" / "workspace.md").write_text("")
        app = self.workspace / "app"
        app.mkdir()
        (app / "a.py").write_text("one\ntwo = 2\nthree\n")
        (app / "spec.md").write_text("# Spec\n\n## Entry\nenter\n\n## Exit\nleave\n")
        (app / ".envrc").write_text("export KEY=secret\n")
        (app / "ignored").write_text("secret\n")
        (app / ".gitignore").write_text("ignored\n")
        subprocess.run(["git", "init", "-q", str(app)], check=True)
        tools = self.root / "tools"
        tools.mkdir()
        for source in (HERE / "delegate.py", *(HERE.parent / "agentq").glob("*.py")):
            shutil.copy(source, tools)
        model = tools / "model"
        model.write_text(MODEL.format(python=sys.executable))
        model.chmod(0o755)
        (tools / "boxq.py").write_text(BOXQ)
        (tools / "policy.json").write_text(
            json.dumps({"limits": {"providers": {"instances": {"opencode": {"binaryPath": str(model), "locked": True}}}}})
        )
        self.configuration = tools / "config.json"
        self.configuration.write_text(
            json.dumps(
                {
                    "bash": "bash",
                    "boxqModule": str(tools / "boxq.py"),
                    "git": "git",
                    "home": str(self.root),
                    "noticeSocket": str(self.root / "none.sock"),
                    "policy": str(tools / "policy.json"),
                    "python": sys.executable,
                    "ticket": "false",
                    "workspace": str(self.root / "workspace"),
                }
            )
        )
        for name in ("delegate.py", "agentq.py"):
            text = (tools / name).read_text()
            (tools / name).write_text(text.replace("/etc/agentq/config.json", str(self.configuration)))
        self.tools = tools
        self.replies = self.root / "replies"
        self.replies.mkdir()

    def brief(self, name, text):
        path = self.workspace / "handoff" / "x" / f"{name}.md"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(textwrap.dedent(text))
        return path

    def ask(self, *replies):
        """Runs delegate on the folder while agentq works once, and gives delegate's result."""
        (self.replies / "replies.json").write_text(json.dumps(replies))
        environment = {**os.environ, "REPLIES": str(self.replies)}
        delegate = subprocess.Popen(
            [sys.executable, self.tools / "delegate.py", "handoff/x"],
            cwd=self.workspace,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
        )
        folder = self.workspace / "agentq" / "questions"
        for _ in range(100):
            if delegate.poll() is not None or list(folder.glob("*.json")):
                break
            try:
                delegate.wait(0.05)
            except subprocess.TimeoutExpired:
                pass
        subprocess.run([sys.executable, self.tools / "agentq.py", "run", "--once"], env=environment, check=True)
        output, _ = delegate.communicate(timeout=20)
        return delegate.returncode, output

    def answer(self, name="q"):
        return (self.workspace / "handoff" / "x" / f"{name}.answer.md").read_text()

    def test_question_sees_only_its_material_and_answers_once(self):
        self.brief("q", "---\nsees: [app/a.py, app/spec.md#Exit]\nanswer: [done, missing]\n---\nIs it there?\n")
        code, output = self.ask("**Done**\n`app/a.py:2: two = 2`\napp/spec.md:7: leave")
        self.assertEqual(code, 0, output)
        self.assertEqual(self.answer().splitlines()[0], "**Done**")
        self.assertNotIn("Let me look", self.answer())
        seen = (self.replies / "saw-0").read_text().splitlines()
        self.assertEqual([name for name in seen if name.startswith("app")], ["app/a.py", "app/spec.md"])
        self.assertFalse(any((self.root / "workspace" / ".questions").iterdir()))
        code, output = self.ask()
        self.assertIn("1 already answered", output)
        self.brief("q", "---\nanswer: [yes, no]\n---\nMended?\n")
        (self.replies / "prompt-0").unlink()
        code, output = self.ask("yes")
        self.assertEqual((code, self.answer().splitlines()[0]), (0, "yes"))

    def test_a_repository_comes_without_its_secrets(self):
        self.brief("q", "---\nsees: [app]\n---\nWhat is this?\n")
        self.assertEqual(self.ask("A program.")[0], 0)
        seen = (self.replies / "saw-0").read_text()
        self.assertIn("app/a.py", seen)
        self.assertNotIn("ignored\n", seen + "\n")
        self.assertNotIn(".envrc", seen)

    def test_a_false_quote_goes_back_once(self):
        self.brief("q", "---\nsees: [app]\nanswer: [done]\n---\nThere?\n")
        code, output = self.ask("done\napp/a.py:2: two = 3", "done\napp/a.py:1: two = 2")
        self.assertEqual(code, 0, output)
        self.assertIn("doesn't say 'two = 3'", (self.replies / "prompt-1").read_text())
        self.assertIn("app/a.py:2: two = 2", self.answer())  # the neighbouring line is put right

    def test_an_answer_false_twice_is_kept_and_marked(self):
        self.brief("q", "---\nsees: [app]\nanswer: [done]\n---\nThere?\n")
        code, _ = self.ask("Perhaps.\napp/none.py:2: x", "Perhaps.")
        self.assertEqual(code, 1)
        self.assertTrue(self.answer().startswith("**This answer failed its check twice:**"))

    def test_many_run_and_a_bad_brief_stops_all(self):
        self.brief("a", "First?\n")
        self.brief("b", "Second?\n")
        code, output = self.ask("one", "one")
        self.assertEqual(code, 0, output)
        self.brief("c", "---\ntouches: [app:a.py]\n---\nChange it.\n")
        self.brief("d", "Third?\n")
        code, output = self.ask()
        self.assertEqual(code, 1)
        self.assertIn("an edit needs both", output)
        self.assertFalse(list((self.workspace / "agentq" / "questions").glob("*.json")))

    def test_an_edit_becomes_a_ticket(self):
        ticket = self.tools / "tk"
        ticket.write_text('#!/bin/sh\nprintf -- "---\\nid: t-1\\nstatus: open\\n---\\n# x\\n" > "$TICKETS_DIR/t-1.md"\necho t-1\n')
        ticket.chmod(0o755)
        self.configuration.write_text(self.configuration.read_text().replace('"false"', json.dumps(str(ticket))))
        app = self.workspace / "app"
        subprocess.run(["git", "-C", app, "add", "-A"], check=True)
        subprocess.run(["git", "-C", app, "-c", "user.name=x", "-c", "user.email=x@x", "commit", "-qm", "x"], check=True)
        self.brief("e", "---\ntouches: [app:a.py]\ncheck: grep -q 'two = 2' a.py\n---\n## What\nKeep two.\n")
        code, output = self.ask("Did it.")
        self.assertEqual(code, 0, output)
        self.assertIn("**What**", (self.workspace / "tickets" / "t-1.md").read_text())
        self.assertIn("diff t-1", self.answer("e"))

    def test_handed_off_work_is_not_handed_on(self):
        (self.workspace / ".agentq").mkdir()
        (self.workspace / ".agentq" / "question.md").write_text("")
        self.brief("q", "Again?\n")
        self.assertIn("cannot delegate again", self.ask()[1])


if __name__ == "__main__":
    unittest.main()
