"""Run check-split.py on a small workspace, sound and with one mistake planted at a time."""

import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

HERE = Path(__file__).parent
SPEC = """# Notes

## Accounts
- **R1** A person can create an account.
- **R2** A taken name is refused.

## Login
- **R3** A person can log in.
"""


def ticket(name, part, proves, touches, deps=(), check="test -f made", planned=True):
    head = {
        "deps": list(deps),
        "spec": [f"app/docs/spec.md#{part}"],
        "touches": [f"app:{path}" for path in touches],
        "targets": {"app": "main"} if planned else {},
    }
    fields = "\n".join(f"{key}: {json.dumps(value)}" for key, value in head.items())
    lines = "\n".join(f"- {line}" for line in proves)
    fence = "```"
    return (
        f"---\nid: {name}\nstatus: open\npriority: 2\n{fields}\n---\n# Ticket {name}\n\n"
        f"## Proves\n{lines}\n\n## Check\n{fence}sh\n{check}\n{fence}\n"
    )


def sound():
    return {
        "a": {
            "part": "Accounts",
            "proves": ["R1, R2: tests/a.py::test_a"],
            "touches": ["a.py", "tests/a.py"],
        },
        "b": {
            "part": "Login",
            "proves": [
                "R3: tests/b.py::test_b",
                "unasked, an empty name: tests/b.py::test_empty",
            ],
            "touches": ["b.py", "tests/b.py"],
        },
    }


@pytest.fixture
def run(tmp_path):
    app = tmp_path / "app"
    (app / "docs").mkdir(parents=True)
    (app / "docs" / "spec.md").write_text(SPEC)
    identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
    for arguments in (
        ["init", "-q", "-b", "main"],
        ["add", "-A"],
        [*identity, "commit", "-qm", "start"],
    ):
        subprocess.run(["git", "-C", app, *arguments], check=True)
    # The workspace's environment isn't what is tested here, so direnv only runs the command.
    direnv = tmp_path / "bin" / "direnv"
    direnv.parent.mkdir()
    direnv.write_text('#!/bin/sh\nshift 2\nexec "$@"\n')
    direnv.chmod(0o755)

    def go(tickets, *arguments):
        (tmp_path / "tickets").mkdir(exist_ok=True)
        for name, fields in tickets.items():
            (tmp_path / "tickets" / f"{name}.md").write_text(ticket(name, **fields))
        done = subprocess.run(
            [sys.executable, HERE / "check-split.py", *arguments],
            cwd=tmp_path,
            env={**os.environ, "PATH": f"{direnv.parent}:{os.environ['PATH']}"},
            capture_output=True,
            text=True,
            check=False,
        )
        return done.returncode, done.stdout + done.stderr

    return go


def test_a_sound_split_passes_and_runs_side_by_side(run):
    code, output = run(sound())
    assert code == 0, output
    assert "round 1: a Ticket a; b Ticket b" in output


def test_tickets_that_share_a_file_run_one_after_the_other(run):
    tickets = sound()
    tickets["b"]["touches"].append("a.py")
    code, output = run(tickets)
    assert code == 0, output
    assert "round 2: b" in output


@pytest.mark.parametrize(
    ("name", "change", "complaint"),
    [
        (
            "a",
            {"proves": ["R1: tests/a.py::test_a"]},
            "R2 (app/docs/spec.md): no ticket proves it",
        ),
        (
            "a",
            {"proves": ["R1, R2, R3: tests/a.py::x"]},
            "proves R3, which isn't in a part it cites",
        ),
        ("a", {"proves": ["R1, R2: tests/gone.py::x"]}, "tests/gone.py doesn't exist"),
        ("a", {"proves": ["R1 and R2 work"]}, "can't read this line"),
        ("a", {"part": "Nowhere"}, "has no heading Nowhere"),
        ("a", {"deps": ["zz"]}, "waits for zz, which doesn't exist"),
        ("a", {"planned": False}, "isn't planned yet"),
        ("a", {"check": "true"}, "already passes before the work"),
        ("a", {"check": "no-such-program"}, "its Check can't run"),
        ("a", {"check": ""}, "has no Check command"),
    ],
)
def test_a_planted_mistake_is_found(run, name, change, complaint):
    tickets = sound()
    tickets[name].update(change)
    code, output = run(tickets)
    assert code == 1
    assert complaint in output


def test_tickets_that_wait_in_a_circle_are_found(run):
    tickets = sound()
    tickets["a"]["deps"], tickets["b"]["deps"] = ["b"], ["a"]
    code, output = run(tickets)
    assert code == 1
    assert "wait for each other: a, b" in output


def test_one_part_can_be_checked_alone(run):
    tickets = sound()
    del tickets["b"]
    assert run(tickets)[0] == 1
    code, output = run(tickets, "app/docs/spec.md#Accounts")
    assert code == 0, output
