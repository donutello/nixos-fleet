"""Print what a person typed after a skill was used, from the logs of Claude Code, Codex and opencode.

Only the person's own typing counts: no agent's words, no tool output, no pasted text, no sub-sessions.
"""

import argparse
import json
import re
import sqlite3
import sys
from datetime import datetime, timedelta
from pathlib import Path

PASTED = re.compile(r"<pasted_content\b.*?</pasted_content[^>]*>", re.S)
NOT_TYPED = re.compile(r"\s*(<[a-z][\w-]*>|\[Request interrupted|# AGENTS\.md instructions)")


def typed(text):
    text = PASTED.sub("[pasted text]", text).strip()
    return "" if NOT_TYPED.match(text) else text


def records(path):
    with path.open(encoding="utf-8", errors="replace") as lines:
        for line in lines:
            try:
                yield json.loads(line)
            except json.JSONDecodeError:
                continue


def uses(skill, value):
    """Whether a tool call loads the skill by its name or opens its file."""
    if isinstance(value, dict):
        name = value.get("skill") or value.get("name") or ""
        # A skill from the Nix store may be listed with its hash before the name, one from a plugin with the plugin's name.
        if isinstance(name, str) and re.fullmatch(rf"([0-9a-z]{{32}}-|[\w-]+:)?{re.escape(skill)}", name):
            return True
    return f"/{skill}/SKILL.md" in json.dumps(value)


def claude(home, skill, since):
    for path in (home / ".claude/projects").glob("*/*.jsonl"):
        if path.stat().st_mtime < since:
            continue
        used, said = False, []
        for record in records(path):
            if record.get("isSidechain") or record.get("isMeta") or record.get("isCompactSummary"):
                continue
            content = (record.get("message") or {}).get("content") or []
            blocks = [{"type": "text", "text": content}] if isinstance(content, str) else content
            for block in blocks:
                if record.get("type") == "assistant" and block.get("type") == "tool_use":
                    used = used or uses(skill, block.get("input"))
                elif record.get("type") == "user" and block.get("type") == "text":
                    if f"<command-name>/{skill}<" in block["text"]:
                        used = True
                    kind = (record.get("origin") or {}).get("kind", "human")
                    if used and kind == "human" and (text := typed(block["text"])):
                        said.append((record.get("timestamp", ""), text))
        yield f"Claude Code {path.stem}", said


def codex(home, skill, since):
    for folder in ("sessions", "archived_sessions"):
        for path in (home / ".codex" / folder).rglob("*.jsonl"):
            if path.stat().st_mtime < since:
                continue
            used, said = False, []
            for record in records(path):
                payload = record.get("payload") or {}
                if record.get("type") == "session_meta" and payload.get("thread_source", "user") != "user":
                    break
                if payload.get("type") in {"function_call", "custom_tool_call"}:
                    used = used or uses(skill, payload.get("arguments") or payload.get("input"))
                item = payload.get("item") or {}
                if used and payload.get("type") == "item_completed" and item.get("type") == "UserMessage":
                    text = typed("\n".join(part.get("text", "") for part in item.get("content") or []))
                    if text:
                        said.append((record.get("timestamp", ""), text))
            yield f"Codex {path.stem}", said


def opencode(home, skill, since):
    query = """
        select part.session_id, part.time_created, part.data, json_extract(message.data, '$.role')
        from part join message on message.id = part.message_id join session on session.id = part.session_id
        where session.parent_id is null and session.time_updated >= ?
          and json_extract(part.data, '$.type') in ('text', 'tool')
        order by part.session_id, part.time_created, part.id"""
    for path in (home / ".local/share/opencode").glob("opencode*.db"):
        with sqlite3.connect(f"file:{path}?mode=ro", uri=True) as database:
            session, used, said = None, False, []
            for current, time, data, role in database.execute(query, (since * 1000,)):
                if current != session:
                    yield f"opencode {session}", said
                    session, used, said = current, False, []
                part = json.loads(data)
                if part["type"] == "tool":
                    used = used or uses(skill, (part.get("state") or {}).get("input"))
                elif used and role == "user" and not part.get("synthetic") and (text := typed(part["text"])):
                    said.append((datetime.fromtimestamp(time / 1000).isoformat(), text))
            yield f"opencode {session}", said


def main(arguments=None, home=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("skill")
    parser.add_argument("--days", type=int, default=60, help="how far back to look (60)")
    options = parser.parse_args(arguments)
    since = (datetime.now() - timedelta(days=options.days)).timestamp()
    found = 0
    for read in (claude, codex, opencode):
        try:
            for name, said in read(home or Path.home(), options.skill, since):
                if said:
                    found += 1
                    print(f"## {name}\n")
                    for time, text in said:
                        print(f"[{time[:16]}] {text}\n")
        except (sqlite3.Error, KeyError, TypeError, AttributeError) as error:
            # A new version of an agent may keep its log differently; silence would look like "nothing was said".
            print(f"{read.__name__}'s log can't be read: {error!r}", file=sys.stderr)
            found = -1
            break
    if found == 0:
        print(f"Nobody typed anything after using {options.skill} in the last {options.days} days.")
    return 1 if found < 0 else 0


if __name__ == "__main__":
    sys.exit(main())
