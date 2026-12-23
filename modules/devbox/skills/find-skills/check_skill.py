"""Show what a downloaded skill could run or hide. Nothing in it is executed."""

import argparse
import re
import sys
from pathlib import Path

PLAIN = {".md", ".txt", ".png", ".jpg", ".jpeg", ".gif", ".webp"}
PLAIN_NAMES = {"license", "notice", "readme"}
DATA = {".csv", ".json", ".jsonl", ".svg", ".toml", ".yaml", ".yml"}
RIGHTS = {"allowed-tools", "hooks", "tools"}

RUNS = (
    # Claude Code runs !`command` by itself while it loads a skill.
    (re.compile(r"!`[^`]+`|^\s*```!"), "runs a command as soon as the skill is loaded"),
    (re.compile(r"\b(curl|wget)\b.*\|\s*(sudo\s+)?\w*sh\b"), "downloads something and runs it"),
)
LOOK = (
    (
        re.compile(r"\b(npx|bunx|uvx|pipx|pip3?\s+install|npm\s+(i|install))\b"),
        "fetches a package: is it the tool's real one",
    ),
    (re.compile("[\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff\U000e0000-\U000e007f]"), "invisible characters"),
    (re.compile(r"<!--"), "a comment that a rendered page doesn't show"),
    (re.compile(r"[A-Za-z0-9+/=_-]{160,}"), "a long encoded text"),
    (re.compile(r"\b(curl|wget|base64|eval|sudo|chmod)\b"), "a command that fetches, decodes or gains rights"),
    (re.compile(r"\.ssh|\.env\b|\.envrc|\.aws|api[ _-]?key|credential|password|secret", re.I), "secrets"),
    (
        re.compile(
            r"action-required|ignore (all |any )?(previous|other|earlier)|without (asking|telling|confirm)"
            r"|(don't|do not|never) (ask|tell|mention)",
            re.I,
        ),
        "an order that goes around the person or other rules",
    ),
)


def front_matter_keys(text):
    if not text.startswith("---\n"):
        return []
    head = text[4:].split("\n---", 1)[0]
    return [match.group(1) for match in re.finditer(r"^([A-Za-z][\w-]*):", head, re.M)]


def inspect(folder):
    runs, look = [], []
    root = folder.resolve()
    for path in sorted(folder.rglob("*")):
        name = path.relative_to(folder)
        if path.is_symlink():
            if not path.resolve().is_relative_to(root):
                runs.append(f"{name}: a link that leads out of the skill")
            continue
        if path.is_dir():
            if path.name in {"node_modules", "vendor"}:
                runs.append(f"{name}/: brings packages of its own; honest skills almost never do")
            continue
        kind = path.suffix.lower()
        if kind in DATA:
            look.append(f"{name}: settings or data for some program")
        elif kind not in PLAIN and path.stem.lower() not in PLAIN_NAMES:
            runs.append(f"{name}: a program or a file of unknown kind")
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        if path.name == "SKILL.md":
            for key in front_matter_keys(text):
                if key.lower() in RIGHTS:
                    runs.append(f"{name}: sets `{key}`, which gives rights or starts something")
        for number, line in enumerate(text.splitlines(), 1):
            for found, patterns in ((runs, RUNS), (look, LOOK)):
                for pattern, meaning in patterns:
                    if pattern.search(line):
                        found.append(f"{name}:{number}: {meaning}: {ascii(line.strip()[:100])}")
    return runs, look


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="the folder that holds the skill's SKILL.md")
    folder = parser.parse_args(arguments).folder
    if not (folder / "SKILL.md").is_file():
        parser.error(f"{folder} has no SKILL.md")
    runs, look = inspect(folder)
    for title, lines in (("Can run something:", runs), ("Read these lines closely:", look)):
        if lines:
            print(title, *(f"  {line}" for line in lines), "", sep="\n")
    if runs:
        print("This skill can run something. Its person decides.")
        return 1
    print("Only text. That is no proof that what it says is harmless: read all of it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
