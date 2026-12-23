import json
import sqlite3
from types import SimpleNamespace

import pytest
from check_change import main as check_change
from said import main as said
from said import uses


def write_lines(path, records):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(record) + "\n" for record in records), encoding="utf-8")


def claude(kind, content, **more):
    return {"type": kind, "timestamp": "2026-01-02T03:04:05Z", "message": {"content": content}, **more}


def test_claude_keeps_only_what_was_typed_after_the_skill(tmp_path, capsys):
    use = [{"type": "tool_use", "name": "Skill", "input": {"skill": "tidy"}}]
    write_lines(
        tmp_path / ".claude/projects/x/one.jsonl",
        [
            claude("user", "before the skill"),
            claude("assistant", use),
            claude("user", [{"type": "tool_result", "content": "tool output"}]),
            claude("user", "a reminder", isMeta=True),
            claude("user", "a finished task", origin={"kind": "task-notification"}),
            claude("user", 'shorter! <pasted_content id="1">a long log</pasted_content id="1">'),
        ],
    )
    assert said(["tidy"], tmp_path) == 0
    out = capsys.readouterr().out
    assert "shorter! [pasted text]" in out
    for other in ("before the skill", "tool output", "a reminder", "a finished task", "a long log"):
        assert other not in out


def test_codex(tmp_path, capsys):
    message = {"type": "UserMessage", "content": [{"type": "text", "text": "wrong order"}]}
    write_lines(
        tmp_path / ".codex/sessions/2026/01/02/one.jsonl",
        [
            {"type": "session_meta", "payload": {"thread_source": "user"}},
            {"payload": {"type": "function_call", "arguments": '{"cmd": "cat .agents/skills/tidy/SKILL.md"}'}},
            {"timestamp": "2026-01-02T03:04:05Z", "payload": {"type": "item_completed", "item": message}},
        ],
    )
    assert said(["tidy"], tmp_path) == 0
    assert "wrong order" in capsys.readouterr().out


def opencode(home, parent=None):
    folder = home / ".local/share/opencode"
    folder.mkdir(parents=True)
    with sqlite3.connect(folder / "opencode.db") as database:
        database.executescript(
            "create table session (id, parent_id, time_updated); create table message (id, data);"
            "create table part (id, message_id, session_id, time_created, data);"
        )
        database.execute("insert into session values ('s', ?, 9e12)", (parent,))
        database.executemany(
            "insert into message values (?, ?)", [("a", '{"role":"assistant"}'), ("u", '{"role":"user"}')]
        )
        parts = [
            ("1", "a", {"type": "tool", "tool": "skill", "state": {"input": {"name": "tidy"}}}),
            ("2", "u", {"type": "text", "text": "too loud"}),
            ("3", "u", {"type": "text", "text": "added by the program", "synthetic": True}),
        ]
        database.executemany(
            "insert into part values (?, ?, 's', ?, ?)", [(i, m, int(i), json.dumps(data)) for i, m, data in parts]
        )


def test_opencode(tmp_path, capsys):
    opencode(tmp_path)
    assert said(["tidy"], tmp_path) == 0
    out = capsys.readouterr().out
    assert "too loud" in out
    assert "added by the program" not in out


def test_a_sub_session_is_no_person(tmp_path, capsys):
    opencode(tmp_path, parent="p")
    assert said(["tidy"], tmp_path) == 0
    assert "Nobody typed anything" in capsys.readouterr().out


def test_an_unknown_log_is_an_error_not_silence(tmp_path, capsys):
    folder = tmp_path / ".local/share/opencode"
    folder.mkdir(parents=True)
    sqlite3.connect(folder / "opencode.db").execute("create table other (id)")
    assert said(["tidy"], tmp_path) == 1
    assert "can't be read" in capsys.readouterr().err


@pytest.mark.parametrize(
    ("name", "result"),
    [("review", True), ("a" * 32 + "-review", True), ("pack:review", True), ("code-review", False)],
)
def test_names(name, result):
    assert uses("review", {"skill": name}) is result


@pytest.fixture
def skill(tmp_path):
    for name in ("old", "new"):
        (tmp_path / name).mkdir()
        (tmp_path / name / "SKILL.md").write_text("Seen 2026-01-01 at Acme.\n", encoding="utf-8")

    def change(text, *job):
        (tmp_path / "new/SKILL.md").write_text(text, encoding="utf-8")
        return check_change([str(tmp_path / "old"), str(tmp_path / "new"), *(["--job", *job] if job else [])])

    return SimpleNamespace(change=change)


def test_a_general_rule_passes_and_old_lines_are_left_alone(skill):
    assert skill.change("Seen 2026-01-01 at Acme.\nPut the answer first.\n", "Acme") == 0


@pytest.mark.parametrize(
    "line", ["As on 2026-02-03.", "See /home/ann/x.", "Fixed in a1b2c3d4.", "Unlike last time, sort.", "As acme wants."]
)
def test_one_jobs_details_fail(skill, line):
    assert skill.change(line + "\n", "Acme") == 1


def test_a_long_skill_may_shrink_but_not_grow(skill, tmp_path):
    assert skill.change("word\n" * 2000) == 1
    (tmp_path / "old/SKILL.md").write_text("word\n" * 3000, encoding="utf-8")
    assert skill.change("word\n" * 2000) == 0
