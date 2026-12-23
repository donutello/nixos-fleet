"""Run stage.py through whole runs on a small workspace, and try to get past each stage without its result."""

import hashlib
import os
import subprocess
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).parent
SPEC = "# Notes\n\n## Accounts\n- **R1** A person can create an account.\n"
TICKET = """---
id: a
status: {status}
priority: 2
deps: []
spec: ["app/docs/spec.md#Accounts"]
touches: ["app:made", "app:tests/a.py"]
targets: {{"app": "main"}}
---
# Accounts

## Proves
- R1: tests/a.py::test_a

## Check
```sh
test -f made
```
"""


class Space:
    def __init__(self, root):
        self.root = root
        # The workspace's environment isn't what is tested here, so direnv only runs the command.
        direnv = root / "bin" / "direnv"
        direnv.parent.mkdir()
        direnv.write_text('#!/bin/sh\nshift 2\nexec "$@"\n')
        direnv.chmod(0o755)
        self.path = f"{direnv.parent}:{os.environ['PATH']}"
        (root / "app").mkdir()
        self.git("init", "-q", "-b", "main")

    def git(self, *arguments):
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        subprocess.run(
            ["git", "-C", self.root / "app", *identity, *arguments], check=True
        )

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def spec(self, text=SPEC):
        self.write("app/docs/spec.md", text)
        self.git("add", "-A")
        self.git("commit", "-qm", "spec")

    def __call__(self, *arguments, words=""):
        done = subprocess.run(
            [sys.executable, HERE / "stage.py", *arguments],
            cwd=self.root,
            env={**os.environ, "PATH": self.path},
            input=words,
            capture_output=True,
            text=True,
            check=False,
        )
        return done.returncode, done.stdout + done.stderr

    def approve(self):
        """What the spec page does when the person approves the text it shows."""
        text = "app/docs/spec.md\n" + (self.root / "app/docs/spec.md").read_text()
        self.write("runs/notes.approved", hashlib.sha256(text.encode()).hexdigest())

    def passes(self, *arguments, words=""):
        code, output = self(*arguments, words=words)
        assert code == 0, output
        return output

    def fails(self, *arguments, words=""):
        code, output = self(*arguments, words=words)
        assert code == 1, output
        assert "Traceback" not in output
        return output


@pytest.fixture
def space(tmp_path):
    return Space(tmp_path)


def test_a_full_run_goes_through_every_stage_and_no_further_than_its_results(space):
    space.passes("start", "notes", "full", "--old", words="Notes, *exactly* so.\n")
    assert "Notes, *exactly* so.\n" in (space.root / "runs/notes.md").read_text()

    assert "idea.md" in space.fails("next", "notes")
    space.write("plans/notes/idea.md", "A")
    assert "interview-me" in space.passes("next", "notes")

    space.write("plans/notes/answers.md", "## Still open\n- the colour\n")
    assert "open questions" in space.fails("next", "notes")
    space.write("plans/notes/answers.md", "## They said\n- red\n\n## Still open\n")
    assert "write-spec" in space.passes("next", "notes")

    assert "there is no spec" in space.fails("next", "notes")
    space.spec()
    assert "hasn't approved" in space.fails("next", "notes")
    space.approve()
    assert "split-work" in space.passes("next", "notes")

    assert "check fails" in space.fails("next", "notes")
    space.write("tickets/a.md", TICKET.format(status="open"))
    assert "build-tickets" in space.passes("next", "notes")

    assert "ticket a is still open" in space.fails("next", "notes")
    (space.root / "tickets/a.md").unlink()
    space.write("tickets/done/a.md", TICKET.format(status="closed"))
    assert "check-against-spec" in space.passes("next", "notes")

    assert "R1 has no answer" in space.fails("next", "notes")
    space.write("spec-check/accounts.md", "R1: done, app/made:1\n")
    assert "compare-old-new" in space.passes("next", "notes")

    assert "hasn't been written" in space.fails("next", "notes")
    space.write("runs/notes-against-old.md", "nothing missing")
    assert "step 5" in space.passes("next", "notes")
    space.write("runs/notes-against-words.md", "all there")
    assert "every stage is done" in space.passes("next", "notes")
    assert "every stage is done" in space.passes("status")


def test_a_spec_changed_after_its_approval_stops_the_run(space):
    space.passes("start", "notes", "quick", "--at", "spec", words="Notes.")
    space.spec()
    space.approve()
    space.passes("next", "notes")
    space.write("tickets/a.md", TICKET.format(status="open"))
    space.spec(SPEC.replace("create", "buy"))
    assert "isn't the text they approved" in space.fails("next", "notes")
    space.passes("back", "notes", "spec", "--why", "accounts cost money")
    assert "hasn't approved" in space.fails("next", "notes")
    space.approve()
    space.passes("next", "notes")
    space.passes("next", "notes")
    assert "accounts cost money" in (space.root / "runs/notes.md").read_text()


def test_an_uncommitted_spec_is_not_finished(space):
    space.passes("start", "notes", "full", "--at", "spec", words="Notes.")
    space.write("app/docs/spec.md", SPEC)
    assert "isn't committed" in space.fails("next", "notes")


def test_hands_free_needs_no_yes_and_leaves_the_idea_as_it_is(space):
    output = space.passes("start", "notes", "hands-free", words="Notes.")
    assert "questions" in output
    space.write("plans/notes/answers.md", "## I decided\n- red\n")
    space.passes("next", "notes")
    space.spec()
    assert "split-work" in space.passes("next", "notes")


def test_a_run_cannot_start_past_the_spec_or_twice_or_without_words(space):
    assert "at the latest" in space.fails(
        "start", "notes", "full", "--at", "building", words="Notes."
    )
    assert "words" in space.fails("start", "notes", "full")
    space.passes("start", "notes", "full", words="Notes.")
    assert "exists already" in space.fails("start", "notes", "full", words="Other.")
    assert "doesn't come before" in space.fails(
        "back", "notes", "building", "--why", "x"
    )
    assert "no run called" in space.fails("next", "nots")


def test_stages_can_be_added_and_left_out_but_not_the_spec(space):
    changes = ("--with", "against-old", "--without", "questions")
    assert "write-spec" in space.passes("start", "a", "quick", *changes, words="Notes.")
    assert '"against-old"' in (space.root / "runs/a.md").read_text()
    changes = ("--without", "spec")
    assert "can't be left out" in space.fails("start", "b", "full", *changes, words="x")


def test_words_that_look_like_the_file_itself_survive(space):
    words = "Notes.\n---\nmode: x\n---\n## Their words\nmore"
    space.passes("start", "notes", "full", words=words)
    space.write("plans/notes/idea.md", "A")
    space.passes("next", "notes")
    assert words in (space.root / "runs/notes.md").read_text()
