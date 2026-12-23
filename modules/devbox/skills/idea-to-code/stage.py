"""Hold the stage of a run from an idea to checked code. A stage ends only when its result is there.

usage: stage.py start NAME full|quick|hands-free [--at STAGE] [--old] [--with STAGE] [--without STAGE]
                (the person's words on standard input)
       stage.py status [NAME]
       stage.py next NAME [SOURCE#PART ...]
       stage.py back NAME STAGE --why REASON

Run it in the workspace. The run is kept in runs/NAME.md. SOURCE#PART names the parts of the spec that were split, when
that wasn't all of it. The person approves a spec on the spec page, which writes that text's fingerprint to
runs/NAME.approved.
"""

import argparse
import hashlib
import importlib.util
import json
import re
import subprocess
import sys
import time
from pathlib import Path

# The skills are separate links side by side, so this one's own target is not where the others are.
SPLIT = Path(__file__).absolute().parent.parent / "split-work" / "check-split.py"
SKILLS = {
    "idea": "rethink-idea",
    "questions": "interview-me",
    "spec": "write-spec",
    "tickets": "split-work",
    "building": "build-tickets",
    "against-spec": "check-against-spec",
    "against-old": "compare-old-new",
    "against-words": "idea-to-code, step 5",
}
LEFT_OUT = {
    "full": set(),
    "quick": {"idea", "against-old"},
    "hands-free": {"idea"},
}


def load_split():
    spec = importlib.util.spec_from_file_location("check_split", SPLIT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def read(name):
    path = Path("runs") / f"{name}.md"
    if not path.is_file():
        sys.exit(f"stage: there is no run called {name}")
    _, head, body = path.read_text().split("---\n", 2)
    pairs = (line.split(": ", 1) for line in head.splitlines())
    return {key: json.loads(value) for key, value in pairs}, body


def write(name, head, body):
    lines = "".join(f"{key}: {json.dumps(value)}\n" for key, value in head.items())
    Path("runs").mkdir(exist_ok=True)
    (Path("runs") / f"{name}.md").write_text(f"---\n{lines}---\n{body}")


def spec_state(split, errors):
    """The spec's files, their requirements and a fingerprint of their text."""
    repositories = {
        path.name: path for path in Path.cwd().iterdir() if (path / ".git").exists()
    }
    sources = split.spec_files(repositories, errors)
    if not sources:
        errors.append("there is no spec (docs/spec.md) in any repository")
    for source in sources:
        name, _, path = source.partition("/")
        if split.git(repositories[name], "status", "--porcelain", "--", path).stdout:
            errors.append(f"{source} isn't committed")
    numbers = split.requirements(Path.cwd(), sources, errors)
    texts = [f"{source}\n{Path(source).read_text()}" for source in sources]
    return numbers, hashlib.sha256("\0".join(texts).encode()).hexdigest()


def missing(name, head, parts):
    """What this run's stage still lacks."""
    stage, errors, plans = head["stage"], [], Path("plans") / name
    if stage == "idea":
        if not (plans / "idea.md").is_file():
            errors.append(f"{plans}/idea.md doesn't hold their choice yet")
        return errors
    if stage == "questions":
        answers = plans / "answers.md"
        text = answers.read_text() if answers.is_file() else ""
        if not text:
            errors.append(f"{answers} doesn't exist yet")
        still = re.search(r"Still open\W*\n(.*?)(?=^#|^\*\*|\Z)", text, re.M | re.S)
        if still and re.search(r"^\s*[-*] ", still.group(1), re.M):
            errors.append(f"{answers} still lists open questions")
        return errors

    split = load_split()
    numbers, fingerprint = spec_state(split, errors)
    if stage == "spec":
        approved = Path("runs") / f"{name}.approved"
        if head["mode"] != "hands-free" and not (
            approved.is_file() and approved.read_text().strip() == fingerprint
        ):
            errors.append("the person hasn't approved this text on the spec page")
        if not errors:
            head["approved"] = fingerprint
        return errors
    if head["approved"] != fingerprint:
        errors.append("the spec isn't the text they approved: go back to spec")

    if stage == "tickets":
        result = subprocess.run([sys.executable, SPLIT, *parts], check=False)
        if result.returncode != 0:
            errors.append("the split's check fails")
    elif stage == "building":
        for ticket in split.tickets.Workspace(Path.cwd()).tickets():
            errors.append(f"ticket {ticket.id} is still open")
    elif stage == "against-spec":
        text = "\n".join(p.read_text() for p in Path("spec-check").rglob("*.md"))
        checked = set(re.findall(r"\bR[0-9]+\b", text))
        for number in sorted(set(numbers) - checked, key=lambda n: int(n[1:])):
            errors.append(f"{number} has no answer in spec-check/")
    else:
        report = Path("runs") / f"{name}-{stage}.md"
        if not report.is_file() or report.stat().st_mtime < head["since"]:
            errors.append(f"{report} hasn't been written in this stage")
    return errors


def show(name, head):
    stage = head["stage"]
    if stage == "done":
        print(f"{name}: every stage is done")
    else:
        print(f"{name} ({head['mode']}): {stage}, with the skill {SKILLS[stage]}")


def start(options):
    if (Path("runs") / f"{options.name}.md").exists():
        sys.exit(f"stage: {options.name} exists already, see status")
    words = sys.stdin.read().strip()
    if not words:
        sys.exit("stage: give the person's words on standard input")
    left_out = LEFT_OUT[options.mode] | (set() if options.old else {"against-old"})
    left_out = (left_out | set(options.without)) - set(options.extra)
    if "spec" in left_out:
        sys.exit("stage: every later stage rests on the spec, it can't be left out")
    stages = [stage for stage in SKILLS if stage not in left_out]
    at = options.at or stages[0]
    if at not in stages:
        sys.exit(f"stage: this run has no stage {at}, only {', '.join(stages)}")
    if at in stages[stages.index("spec") + 1 :]:
        sys.exit("stage: start at spec at the latest, so that the spec gets its yes")
    head = {"mode": options.mode, "stages": stages, "stage": at}
    head |= {"since": time.time(), "approved": ""}
    body = f"\n## Their words\n\n{words}\n\n## Decided for them\n\n## Log\n\n"
    write(options.name, head, body)
    show(options.name, head)


def move(options, head, body, stage, note):
    head |= {"stage": stage, "since": time.time()}
    day = time.strftime("%Y-%m-%d")
    write(options.name, head, f"{body.rstrip()}\n- {day} {note}\n")
    show(options.name, head)


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("start")
    command.add_argument("name")
    command.add_argument("mode", choices=LEFT_OUT)
    command.add_argument("--at", choices=SKILLS)
    command.add_argument("--old", action="store_true")
    command.add_argument(
        "--with", dest="extra", action="append", default=[], choices=SKILLS
    )
    command.add_argument("--without", action="append", default=[], choices=SKILLS)
    command = commands.add_parser("status")
    command.add_argument("name", nargs="?")
    command = commands.add_parser("next")
    command.add_argument("name")
    command.add_argument("parts", nargs="*")
    command = commands.add_parser("back")
    command.add_argument("name")
    command.add_argument("stage", choices=SKILLS)
    command.add_argument("--why", required=True)
    options = parser.parse_args()

    if options.command == "start":
        return start(options)
    if options.command == "status":
        runs = [path.stem for path in sorted(Path("runs").glob("*.md"))]
        for name in [options.name] if options.name else runs:
            if (Path("runs") / f"{name}.md").read_text().startswith("---\nmode: "):
                show(name, read(name)[0])
        return None

    head, body = read(options.name)
    stage, stages = head["stage"], head["stages"]
    if options.command == "back":
        order = [*stages, "done"]
        if options.stage not in order[: order.index(stage)]:
            sys.exit(f"stage: {options.stage} doesn't come before {stage} in this run")
        note = f"back from {stage} to {options.stage}: {options.why}"
        return move(options, head, body, options.stage, note)
    if stage == "done":
        sys.exit("stage: every stage is done")
    errors = missing(options.name, head, options.parts)
    if errors:
        for error in errors:
            print(f"stage: {error}", file=sys.stderr)
        sys.exit(f"stage: {stage} isn't finished")
    note = f"{stage} finished"
    return move(options, head, body, [*stages, "done"][stages.index(stage) + 1], note)


if __name__ == "__main__":
    main()
