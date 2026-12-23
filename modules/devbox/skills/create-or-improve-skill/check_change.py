"""Check that a changed skill stays short, and that what was added is about the work in general, not about one job."""

import argparse
import re
import sys
from pathlib import Path

LIMIT = 6500  # bytes of SKILL.md: about a page and a half
ONE_JOB = (
    (re.compile(r"\b20\d\d-\d\d-\d\d\b|\b\d\d-\d\d \d\d:\d\d\b"), "a date"),
    (re.compile(r"/(home|workspace|Users)/\S+"), "somebody's folder"),
    (re.compile(r"\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b"), "a commit or an ID"),
    (re.compile(r"\b(this|last|previous) (time|session|job)\b", re.I), "one occasion"),
)


def added(old, new):
    before = {line.strip() for path in old.rglob("*.md") for line in path.read_text(encoding="utf-8").splitlines()}
    for path in sorted(new.rglob("*.md")):
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if line.strip() and line.strip() not in before:
                yield f"{path.relative_to(new)}:{number}", line


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("old", type=Path, help="a copy of the skill's folder from before the change")
    parser.add_argument("new", type=Path, help="the changed folder")
    parser.add_argument("--job", nargs="+", default=[], help="names from the corrected work: project, files, people")
    options = parser.parse_args(arguments)
    problems = []
    for place, line in added(options.old, options.new):
        for pattern, meaning in ONE_JOB:
            if pattern.search(line):
                problems.append(f"{place}: names {meaning}: {line.strip()[:100]}")
        for word in options.job:
            if re.search(rf"(?<!\w){re.escape(word)}(?!\w)", line, re.I):
                problems.append(f"{place}: names {word!r}: {line.strip()[:100]}")
    before, after = ((folder / "SKILL.md").stat().st_size for folder in (options.old, options.new))
    if after > LIMIT and after > before:
        problems.append(f"SKILL.md grew from {before} to {after} bytes; over {LIMIT}, something has to leave first")
    print("\n".join(problems) or f"Fine: {before} bytes before, {after} after.")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
