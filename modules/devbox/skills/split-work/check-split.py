"""Check that a workspace's open tickets cover a spec or plan, and show which can run together.

usage: check-split.py [--no-run] [SOURCE[#PART] ...]

SOURCE is a Markdown file relative to the workspace. Without one, every repository's docs/spec.md or docs/spec/ is
checked. --no-run skips running the Checks.
"""

import argparse
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, os.environ.get("AGENTQ_LIBRARY", "/etc/agentq"))
import tickets

REQUIREMENT = re.compile(r"^\s*(?:[-*]\s+)?\*\*(R[0-9]+)\*\*", re.MULTILINE)
PROOF = re.compile(r"^(R[0-9]+(?:\s*,\s*R[0-9]+)*|unasked\b.*?):\s+(\S+)$")
QUIET = {**os.environ, "GIT_TERMINAL_PROMPT": "0"}


def without_code(text):
    return re.sub(r"^```.*?^```[ \t]*$", "", text, flags=re.DOTALL | re.MULTILINE)


def spec_files(repositories, errors):
    """Every repository's spec, as workspace-relative paths."""
    found = []
    for name, repository in sorted(repositories.items()):
        single = repository / "docs" / "spec.md"
        directory = repository / "docs" / "spec"
        if single.is_file() and directory.is_dir():
            errors.append(f"{name}: has both docs/spec.md and docs/spec/, keep one")
        elif single.is_file():
            found.append(f"{name}/docs/spec.md")
        elif directory.is_dir():
            found += [
                f"{name}/docs/spec/{path.name}"
                for path in sorted(directory.glob("*.md"))
                if path.name != "README.md"
            ]
    return found


def requirements(workspace, sources, errors):
    """Map each requirement number to the file it stands in."""
    result = {}
    for source in sources:
        text = without_code(tickets.spec_text(workspace, source))
        numbers = REQUIREMENT.findall(text)
        if not numbers:
            errors.append(f"{source}: has no numbered requirements (**R1** ...)")
        for number in numbers:
            if number in result:
                errors.append(
                    f"{number}: stands twice, in {result[number]} and {source}"
                )
            result[number] = source
    return result


def git(repository, *arguments):
    return subprocess.run(
        ["git", "-C", str(repository), *arguments],
        capture_output=True,
        text=True,
        env=QUIET,
        check=False,
    )


def exists_on_target(ticket, repositories, path):
    return any(
        git(
            repositories[name], "cat-file", "-e", f"{ticket.targets[name]}:{path}"
        ).returncode
        == 0
        for name in ticket.repositories()
        if name in repositories and name in ticket.targets
    )


def check_ticket(ticket, workspace, repositories, known, wanted, proved, errors):
    """Check one ticket's fields, and record the requirements it proves."""
    touched = [tickets.split_touch(touch) for touch in ticket.touches]
    if not touched:
        errors.append(f"{ticket.id}: names no files (touches)")
    for name in {name for name, _ in touched}:
        if name not in repositories:
            errors.append(f"{ticket.id}: there is no repository {name}")
        elif name not in ticket.targets:
            errors.append(f"{ticket.id}: isn't planned yet (agentq replan {ticket.id})")

    cited = set()
    if not ticket.spec:
        errors.append(f"{ticket.id}: cites no part of the spec")
    for part in ticket.spec:
        cited.update(
            REQUIREMENT.findall(without_code(tickets.spec_text(workspace, part)))
        )

    for dependency in ticket.dependencies:
        if dependency not in known:
            errors.append(f"{ticket.id}: waits for {dependency}, which doesn't exist")

    lines = tickets.section_list(ticket.body, "Proves")
    if not lines:
        errors.append(f"{ticket.id}: proves nothing (## Proves)")
    for line in lines:
        match = PROOF.match(line)
        if match is None:
            errors.append(f"{ticket.id}: can't read this line under Proves: {line}")
            continue
        path = match.group(2).partition("::")[0]
        if path not in {touch for _, touch in touched} and not exists_on_target(
            ticket, repositories, path
        ):
            errors.append(
                f"{ticket.id}: {path} doesn't exist and isn't in the ticket's files"
            )
        if match.group(1).startswith("unasked"):
            continue
        for number in re.findall(r"R[0-9]+", match.group(1)):
            if number not in cited:
                errors.append(
                    f"{ticket.id}: proves {number}, which isn't in a part it cites"
                )
            elif number in wanted:
                proved.add(number)


def run_check(ticket, workspace, repositories, errors):
    """Run a ticket's Check on the code as it is now: it has to run, and it has to fail."""
    names = ticket.repositories()
    if any(name not in repositories or name not in ticket.targets for name in names):
        return
    with tempfile.TemporaryDirectory(prefix="check-split-") as temporary:
        root = Path(temporary)
        added = []
        try:
            for name in names:
                made = git(
                    repositories[name],
                    "worktree",
                    "add",
                    "--detach",
                    str(root / name),
                    ticket.targets[name],
                )
                if made.returncode != 0:
                    errors.append(
                        f"{ticket.id}: no worktree for {name}: {made.stderr.strip()}"
                    )
                    return
                added.append(name)
            result = subprocess.run(
                ["direnv", "exec", str(workspace), "bash", "-c", ticket.check],
                cwd=root / names[0] if len(names) == 1 else root,
                env={
                    **QUIET,
                    "AGENTQ_TICKET": ticket.id,
                    "AGENTQ_TICKET_ROOT": str(root),
                    "AGENTQ_WORKSPACE": str(workspace),
                },
                capture_output=True,
                text=True,
                check=False,
            )
            if result.returncode in (126, 127):
                output = (result.stdout + result.stderr).strip()[-500:]
                errors.append(f"{ticket.id}: its Check can't run: {output}")
            elif result.returncode == 0:
                errors.append(f"{ticket.id}: its Check already passes before the work")
        finally:
            for name in added:
                git(
                    repositories[name],
                    "worktree",
                    "remove",
                    "--force",
                    str(root / name),
                )


def rounds(active, errors):
    """Group tickets into rounds that can run together: waits done, and no file shared."""
    waiting = {ticket.id: ticket for ticket in active}
    result = []
    while waiting:
        ready = [
            ticket
            for ticket in waiting.values()
            if not any(d in waiting for d in ticket.dependencies)
        ]
        if not ready:
            errors.append(
                f"these tickets wait for each other: {', '.join(sorted(waiting))}"
            )
            break
        taken, now = set(), []
        for ticket in sorted(ready, key=lambda ticket: (ticket.priority, ticket.id)):
            if taken.isdisjoint(ticket.touches):
                taken.update(ticket.touches)
                now.append(ticket)
        for ticket in now:
            del waiting[ticket.id]
        result.append(now)
    return result


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--no-run", action="store_true")
    parser.add_argument("sources", nargs="*")
    options = parser.parse_args()

    workspace = Path.cwd().resolve()
    store = tickets.Workspace(workspace)
    active = store.tickets()
    known = {ticket.id for ticket in active + store.closed_heads()}
    repositories = {
        path.name: path for path in workspace.iterdir() if (path / ".git").exists()
    }
    errors = [] if active else ["there are no open tickets"]

    try:
        sources = options.sources or spec_files(repositories, errors)
        if not sources:
            errors.append("found no spec: name a file, or add docs/spec.md")
        wanted = requirements(workspace, sources, errors)
    except tickets.TicketError as error:
        sys.exit(f"split: {error}")

    proved, sound = set(), []
    for ticket in active:
        try:
            before = len(errors)
            check_ticket(ticket, workspace, repositories, known, wanted, proved, errors)
            _ = ticket.check  # Raises when the ticket has none.
            if len(errors) == before:
                sound.append(ticket)
        except tickets.TicketError as error:
            errors.append(f"{ticket.id}: {error}")

    for number in sorted(set(wanted) - proved, key=lambda number: int(number[1:])):
        errors.append(f"{number} ({wanted[number]}): no ticket proves it")

    if not options.no_run:
        for ticket in sound:
            run_check(ticket, workspace, repositories, errors)

    try:
        for index, group in enumerate(rounds(active, errors), 1):
            print(
                f"round {index}: "
                + "; ".join(f"{ticket.id} {ticket.title}" for ticket in group)
            )
    except tickets.TicketError:
        pass  # Already reported above, with the ticket's name.

    if errors:
        for error in errors:
            print(f"split: {error}", file=sys.stderr)
        sys.exit(1)
    print(f"split: {len(wanted)} requirements, {len(active)} tickets, nothing missing")


if __name__ == "__main__":
    main()
