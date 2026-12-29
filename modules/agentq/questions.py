"""Questions handed to a session that may only read: its material, and the check of its answer."""

import hashlib
from pathlib import Path
import re
import shutil
import subprocess

import tickets

PRIVATE = {".direnv", ".env", ".envrc", ".git", ".venv", "node_modules"}
QUOTE = re.compile(r"(?P<path>[^\s`'\"():*>]+):(?P<first>\d+)(?:-(?P<last>\d+))?: ?(?P<text>.*)")


def identifier(name, text):
    return "question-" + hashlib.sha256(f"{name}\0{text}".encode()).hexdigest()[:16]


def private(path):
    return any(part in PRIVATE or part.startswith(".env.") for part in Path(path).parts)


def files_below(directory, git):
    """The files of a folder: what Git knows or would add, so that nothing ignored, such as a secret, comes along."""
    listing = subprocess.run(
        [git, "-C", str(directory), "ls-files", "-coz", "--exclude-standard"],
        capture_output=True,
        check=False,
        text=True,
    )
    if listing.returncode == 0:
        names = sorted(name for name in listing.stdout.split("\0") if name)
    else:
        names = sorted(
            str(path.relative_to(directory)) for path in directory.rglob("*")
        )
    for name in names:
        path = directory / name
        if path.is_file() and not path.is_symlink() and not private(name):
            yield path


def copy_material(workspace, sees, target, git):
    """Copies what a question may see. A part of a document keeps its line numbers: the rest of its file is empty."""
    workspace = Path(workspace).resolve()
    kept = {}
    for entry in sees:
        name, heading = tickets.split_spec(entry)
        source = (workspace / name).resolve()
        if not source.is_relative_to(workspace) or private(name):
            raise tickets.TicketError(f"a question may not see {entry}")
        if not source.exists():
            raise tickets.TicketError(f"there is no {name} in {workspace}")
        if heading is not None:
            part = tickets.spec_text(workspace, entry)
            before = source.read_text(encoding="utf-8").split(part, 1)[0].count("\n")
            kept.setdefault(name, set()).update(
                range(before, before + len(part.splitlines()))
            )
            continue
        for path in files_below(source, git) if source.is_dir() else [source]:
            destination = target / path.relative_to(workspace)
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, destination)
    for name, lines in kept.items():
        destination = target / name
        if destination.exists():
            continue
        text = (workspace / name).read_text(encoding="utf-8").splitlines()
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_text(
            "".join(
                (line if number in lines else "") + "\n"
                for number, line in enumerate(text[: max(lines) + 1])
            ),
            encoding="utf-8",
        )


def prompt(request):
    seen = (
        "You see a copy of: " + ", ".join(request["sees"]) + ". It lies in the folder you start in, under the same paths."
        if request["sees"]
        else "There are no files for this: everything you need is in the text above."
    )
    words = (
        "\nBegin it with one of these words, on a line of its own: " + ", ".join(request["answer"]) + "."
        if request["answer"]
        else ""
    )
    return f"""{request["brief"].strip()}

---

{seen} Change nothing, read no files outside that folder and hand nothing on. If you have web tools, use them as the
question needs. Nobody can answer you while you work.

Your last message is the whole answer; nothing else you write is passed on.{words}
Quote each line you rest on as `path:line: text`, on a line of its own, with the text exactly as it stands there: a program
compares every quote with the file.
"""


def again(faults):
    return (
        "A program compared your answer with the files and found:\n\n"
        + "\n".join(f"- {fault}" for fault in faults)
        + "\n\nLook again, and if that changes what you found, say so. Then give the whole answer once more, not only the "
        "mended lines."
    )


def plain(text):
    return " ".join(text.replace("`", "").split())


def check_answer(answer, words, material):
    """The answer, with quotes that name a neighbouring line put right, and what is wrong with it."""
    material = Path(material)
    faults = []
    if words:
        first = re.match(r"[\W_]*([\w-]+)", answer)
        if first is None or first.group(1).lower() not in {word.lower() for word in words}:
            faults.append("it doesn't begin with one of: " + ", ".join(words))
    suffixes = {path.suffix for path in material.rglob("*") if path.is_file() and path.suffix}

    def look(match):
        name = match["path"].removeprefix("./")
        quoted = plain(match["text"]).removesuffix("…").removesuffix("...").strip()
        path = material / name
        if not quoted or name.startswith("/") or ".." in Path(name).parts:
            return match[0]
        if not path.is_file():
            if "/" in name or Path(name).suffix in suffixes:
                faults.append(f"it quotes {name}, which is no file here")
            return match[0]
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        first = int(match["first"])
        if quoted in plain(" ".join(lines[max(first - 1, 0) : int(match["last"] or first)])):
            return match[0]
        places = [number for number, line in enumerate(lines, 1) if quoted in plain(line)]
        if len(places) == 1:
            return f"{match['path']}:{places[0]}: {match['text']}"
        faults.append(
            f"{name}:{first} doesn't say {quoted[:120]!r}"
            + (f"; lines {', '.join(map(str, places[:5]))} do" if places else ", nor does any other line of that file")
        )
        return match[0]

    return QUOTE.sub(look, answer), faults
