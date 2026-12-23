#!/usr/bin/env python3
"""Hand briefs to fresh sessions, wait for them, and write each answer beside its brief.

A brief is a Markdown file. Its frontmatter makes it a question (`sees`, `answer`) or an edit (`touches`, `check`).
"""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import tomllib

import questions
import tickets
import yaml

AGENTQ_CONFIG = Path("/etc/agentq/config.json")
LISTS = {"answer", "sees", "spec", "touches"}
FIELDS = LISTS | {"check", "kind", "priority", "reviewer", "role"}


class DelegateError(Exception):
    pass


def is_workspace(path):
    return (path / ".agents" / "workspace.md").is_file() or (
        (path / ".envrc").is_file() and (path / "nix" / "flake.nix").is_file()
    )


def find_workspace(start):
    for candidate in (start, *start.parents):
        if is_workspace(candidate):
            return candidate
    raise DelegateError(f"no workspace contains {start}")


def reject_nested_delegation(start):
    if os.environ.get("AGENTQ_TICKET"):
        raise DelegateError("a delegated task cannot delegate again")
    for candidate in (start, *start.parents):
        # The private ticket marker remains above the session when it enters a repository.
        if any((candidate / ".agentq" / name).is_file() for name in ("question.md", "ticket.md")):
            raise DelegateError("a delegated task cannot delegate again")


def read_configuration():
    try:
        with AGENTQ_CONFIG.open(encoding="utf-8") as stream:
            return json.load(stream)
    except (OSError, UnicodeError, ValueError) as error:
        raise DelegateError(f"cannot read agentq's configuration: {error}") from error


def plan(configuration, workspace, identifier):
    result = subprocess.run(
        [
            configuration["python"],
            str(Path(__file__).with_name("agentq.py")),
            "--config",
            str(AGENTQ_CONFIG),
            "--workspace",
            str(workspace),
            "replan",
            identifier,
        ],
        capture_output=True,
        check=False,
        text=True,
    )
    if result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()
        raise DelegateError(
            f"ticket {identifier} was made but could not be planned; look at it before trying again: {detail}"
        )


def recorded_output(workspace, identifier, ticket):
    path = workspace / "agentq" / "runs" / identifier / "check.log"
    try:
        output = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        output = ""
    if not output:
        output = ticket.notes or "No Check output was recorded."
    return output.rstrip()


class Brief:
    def __init__(self, path, workspace):
        self.path = path
        self.name = str(path.relative_to(workspace)) if path.is_relative_to(workspace) else str(path)
        text = path.read_text(encoding="utf-8")
        self.id = questions.identifier(self.name, text)
        self.answer_path = path.with_name(f"{path.stem}.answer.md")
        self.fields, self.body = {}, text
        if text.startswith("---\n"):
            top, separator, body = text[4:].partition("\n---\n")
            if not separator:
                raise DelegateError(f"{self.name}: its frontmatter has no closing ---")
            try:
                # As plain text: YAML would read the answer words "yes" and "no" as true and false.
                self.fields = yaml.load(top, Loader=yaml.BaseLoader) or {}
            except yaml.YAMLError as error:
                raise DelegateError(f"{self.name}: its frontmatter isn't YAML: {error}") from error
            self.body = body
        self.check()

    def fail(self, message):
        raise DelegateError(f"{self.name}: {message}")

    def check(self):
        if not isinstance(self.fields, dict):
            self.fail("its frontmatter must be a list of names and values")
        if unknown := sorted(set(self.fields) - FIELDS):
            self.fail(f"unknown in its frontmatter: {', '.join(map(str, unknown))}")
        for field in LISTS:
            value = self.fields.get(field) or []
            value = value if isinstance(value, list) else [value]
            self.fields[field] = [str(item).strip() for item in value]
        if not self.body.strip():
            self.fail("it says nothing")
        self.is_edit = bool(self.fields["touches"] or self.fields.get("check"))
        if self.is_edit:
            if not self.fields["touches"] or not str(self.fields.get("check") or "").strip():
                self.fail("an edit needs both `touches` and `check`")
            if self.fields["answer"] or self.fields["sees"]:
                self.fail("`sees` and `answer` belong to a question, `touches` and `check` to an edit")
            for touch in self.fields["touches"]:
                tickets.split_touch(touch)
        for part in (*self.fields["spec"], *self.fields["sees"]):
            tickets.split_spec(part)
        priority = str(self.fields.get("priority") or 2)
        if priority not in list("01234"):
            self.fail("`priority` goes from 0, the first, to 4")
        self.fields["priority"] = int(priority)
        role = self.fields.get("role")
        if role:
            queue = Path(tickets.load_json(AGENTQ_CONFIG, {}).get("queue") or "/nonexistent")
            roles = tomllib.loads(queue.read_text(encoding="utf-8")).get("roles", {}) if queue.is_file() else {}
            if roles and role not in roles:
                self.fail(f"there is no role {role}; there are {', '.join(sorted(roles))}")

    def mark(self):
        return f"<!-- {self.id} -->"

    def answered(self):
        """An answer counts only for the brief as it stands: a mended brief is sent again."""
        return self.answer_path.is_file() and self.mark() in self.answer_path.read_text(encoding="utf-8")

    def write(self, text):
        tickets.atomic_write(self.answer_path, f"{text.strip()}\n\n{self.mark()}\n")


class Question:
    """A question waits in the workspace's queue folder until agentq has answered it."""

    def __init__(self, brief, workspace, _configuration):
        self.brief = brief
        folder = workspace / "agentq" / "questions"
        self.request = folder / f"{brief.id}.json"
        self.result = folder / f"{brief.id}.result.json"
        if self.result.exists() or self.request.exists():
            return
        for seen in brief.fields["sees"]:
            if not (workspace / tickets.split_spec(seen)[0]).exists():
                brief.fail(f"there is no {seen} in {workspace}")
        tickets.save_json(
            self.request,
            {
                "answer": brief.fields["answer"],
                "asked": time.time(),
                "brief": brief.body,
                "priority": brief.fields["priority"],
                "role": brief.fields.get("role") or "cheap-reader",
                "sees": brief.fields["sees"],
            },
        )

    def finished(self):
        if not self.result.exists():
            return None
        result = tickets.load_json(self.result, {})
        self.request.unlink(missing_ok=True)
        self.result.unlink()
        if result.get("error"):
            return False, f"no answer: {result['error']}"
        text = result["answer"]
        if result["faults"]:
            text = (
                "**This answer failed its check twice:**\n\n"
                + "\n".join(f"- {fault}" for fault in result["faults"])
                + "\n\n---\n\n"
                + text
            )
        self.brief.write(text)
        return not result["faults"], "answered" if not result["faults"] else "answered, but its check failed twice"


class Edit:
    """An edit is a ticket, which agentq builds in a worktree, checks and has reviewed like any other."""

    def __init__(self, brief, workspace, configuration):
        self.brief = brief
        self.store = tickets.Workspace(workspace)
        self.workspace = workspace
        for ticket in (*self.store.tickets(), *self.store.closed_heads()):
            if ticket.data.get("brief") == brief.id:
                self.ticket = ticket.id
                return
        fields = brief.fields
        data = {
            "brief": brief.id,
            "check": str(fields["check"]).strip(),
            "kind": fields.get("kind") or "task",
            "priority": fields["priority"],
            "role": fields.get("role") or "writer",
            "spec": fields["spec"],
            "touches": sorted(fields["touches"]),
        }
        if fields.get("reviewer"):
            data["reviewer"] = fields["reviewer"]
        title = f"Handed off: {brief.name}"
        self.ticket = tickets.create_ticket(
            self.store, configuration["ticket"], title, data, ticket_body(brief, title)
        ).id
        plan(configuration, workspace, self.ticket)

    def finished(self):
        ticket = self.store.get(self.ticket, include_done=True)
        if ticket.data.get("awaiting-review") or ticket.data.get("approval") or ticket.status == "closed":
            passed, said = True, "Its check passed. That isn't a review: read the change before you rely on it."
        elif ticket.data.get("failed"):
            passed, said = False, "It failed. Read why, then change the brief or do it yourself."
        elif ticket.data.get("replan"):
            passed, said = False, "What it builds on has changed: read the notes, then plan the ticket again."
        else:
            return None
        output = recorded_output(self.workspace, ticket.id, ticket)
        self.brief.write(
            f"{said}\n\nThe change: `agentq --workspace {self.workspace} diff {ticket.id}`\n\n"
            f"The check, `{ticket.check}`, printed:\n\n````text\n{output}\n````"
        )
        return passed, f"{'check passed' if passed else 'failed'} ({ticket.id})"


def ticket_body(brief, title):
    parts = [
        f"# {title}",
        "## Goal",
        # A heading of the brief's own would end the ticket's Goal section.
        re.sub(r"^#+[ \t]+(.+)$", r"**\1**", brief.body.strip(), flags=re.MULTILINE),
        "This was handed to you: do it yourself, and don't hand it on.",
    ]
    if brief.fields["spec"]:
        parts.extend(["## Spec parts", *(f"- {part}" for part in brief.fields["spec"])])
    parts.extend(["## Touches", *(f"- {touch}" for touch in brief.fields["touches"])])
    parts.extend(["## Check", f"```sh\n{str(brief.fields['check']).strip()}\n```", "## Notes"])
    return "\n\n".join(parts) + "\n"


def collect(paths):
    found = []
    for path in paths:
        path = Path(path).resolve()
        if path.is_dir():
            found.extend(sorted(path.glob("*.md")))
        elif path.is_file():
            found.append(path)
        else:
            raise DelegateError(f"there is no brief at {path}")
    briefs = [path for path in dict.fromkeys(found) if not path.name.endswith(".answer.md")]
    if not briefs:
        raise DelegateError("there is no brief there: a brief is a Markdown file")
    return briefs


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("brief", nargs="+", help="a brief, or a folder of them; those with an answer are left out")
    arguments = parser.parse_args()
    start = Path.cwd().resolve(strict=True)
    reject_nested_delegation(start)
    workspace = find_workspace(start)

    # Every brief is read before the first is sent, so that a fault in one doesn't leave half a folder running.
    briefs = [Brief(path, workspace) for path in collect(arguments.brief)]
    waiting = [brief for brief in briefs if not brief.answered()]
    if len(waiting) < len(briefs):
        print(f"{len(briefs) - len(waiting)} already answered")
    configuration = read_configuration()
    work = [(Edit if brief.is_edit else Question)(brief, workspace, configuration) for brief in waiting]
    well = True
    try:
        while work:
            for item in list(work):
                outcome = item.finished()
                if outcome is None:
                    continue
                work.remove(item)
                well = well and outcome[0]
                print(f"{item.brief.name}: {outcome[1]}", flush=True)
            if work:
                time.sleep(2)
    except KeyboardInterrupt:
        print("delegate: they go on without you; run the same command again to collect the answers", file=sys.stderr)
        return 130
    return 0 if well else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (DelegateError, tickets.TicketError, OSError, ValueError) as error:
        print(f"delegate: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
