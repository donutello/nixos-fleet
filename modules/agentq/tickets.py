"""Ticket storage, claims, fingerprints and first-try accounting.

Ordinary fields remain compatible with ``tk``. Queue metadata is JSON in
additional frontmatter fields, which is also valid YAML. Spec paths are
workspace-relative and may select a Markdown section with ``#Heading``.
Touches use ``repository:path`` so one ticket can span several repositories.
"""

import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import time
from contextlib import contextmanager
from datetime import datetime, timezone

CLAIM_EXPIRY = 3600
STANDARD_FIELDS = [
    "id",
    "status",
    "deps",
    "links",
    "created",
    "type",
    "priority",
    "assignee",
    "external-ref",
    "parent",
    "tags",
]
HEAD_FIELDS = STANDARD_FIELDS + [
    "agent",
    "brief",
    "check",
    "kind",
    "level",
    "merged-at",
    "merged-commits",
    "merged-hashes",
    "reviewer",
    "role",
    "spec",
    "spec-hashes",
    "targets",
    "touch-hashes",
    "touches",
]


class TicketError(Exception):
    pass


def utc_now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def atomic_write(path, content, mode=0o600):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    try:
        with temporary.open("w", encoding="utf-8") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


def save_json(path, value):
    atomic_write(path, json.dumps(value, indent=2, sort_keys=True) + "\n")


def load_json(path, default):
    try:
        with Path(path).open(encoding="utf-8") as stream:
            return json.load(stream)
    except FileNotFoundError:
        return default
    except (OSError, UnicodeError, ValueError) as error:
        raise TicketError(f"cannot read JSON from {path}: {error}") from error


@contextmanager
def file_lock(path):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with path.open("a+", encoding="utf-8") as stream:
        os.chmod(path, 0o600)
        fcntl.flock(stream.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(stream.fileno(), fcntl.LOCK_UN)


# What `tk` can read back in a list, and `parse_value` as the same text.
PLAIN_ITEM = re.compile(r"(?!(?:true|false|null)$)[A-Za-z][A-Za-z0-9_./:-]*")


def parse_value(raw):
    raw = raw.strip()
    if raw.startswith(("[", "{", '"')) or raw in {"true", "false", "null"}:
        try:
            return json.loads(raw)
        except ValueError:
            if raw.startswith("[") and raw.endswith("]"):
                # `tk` writes and reads its lists without quotes.
                items = re.findall(r'"(?:[^"\\]|\\.)*"|[^,\s][^,]*', raw[1:-1])
                return [json.loads(item) if item.startswith('"') else item.strip() for item in items]
            return raw
    if re.fullmatch(r"-?[0-9]+", raw):
        return int(raw)
    return raw


def format_value(value):
    if isinstance(value, list) and value and all(isinstance(item, str) and PLAIN_ITEM.fullmatch(item) for item in value):
        return f"[{', '.join(value)}]"
    if isinstance(value, (dict, list, bool, int, float)) or value is None:
        return json.dumps(value, ensure_ascii=False, sort_keys=True)
    value = str(value)
    if "\n" in value or parse_value(value) != value:
        return json.dumps(value, ensure_ascii=False)
    return value


def parse_document(text, path):
    lines = text.splitlines()
    if len(lines) < 3 or lines[0] != "---":
        raise TicketError(f"{path} has no YAML frontmatter")
    try:
        end = lines.index("---", 1)
    except ValueError as error:
        raise TicketError(f"{path} has unterminated frontmatter") from error
    data = {}
    for line in lines[1:end]:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if ":" not in line:
            raise TicketError(f"{path} has an invalid frontmatter line: {line}")
        key, raw = line.split(":", 1)
        data[key.strip()] = parse_value(raw)
    return data, "\n".join(lines[end + 1 :]).strip() + "\n"


def serialise_document(data, body):
    keys = [key for key in STANDARD_FIELDS if key in data]
    keys.extend(sorted(key for key in data if key not in STANDARD_FIELDS))
    lines = ["---"]
    lines.extend(f"{key}: {format_value(data[key])}" for key in keys)
    lines.append("---")
    return "\n".join(lines) + "\n" + body.strip() + "\n"


def section(body, name):
    match = re.search(
        rf"^##[ \t]+{re.escape(name)}[ \t]*$",
        body,
        flags=re.IGNORECASE | re.MULTILINE,
    )
    if match is None:
        return ""
    following = re.search(r"^##[ \t]+", body[match.end() :], flags=re.MULTILINE)
    end = match.end() + following.start() if following else len(body)
    return body[match.end() : end].strip()


def section_list(body, *names):
    for name in names:
        value = section(body, name)
        if value:
            return [
                match.group(1).strip().strip("`")
                for match in re.finditer(r"^[-*][ \t]+(.+)$", value, re.MULTILINE)
            ]
    return []


def check_section(body):
    value = section(body, "Check")
    if not value:
        return ""
    fenced = re.search(r"```[^\n]*\n(.*?)```", value, re.DOTALL)
    return (fenced.group(1) if fenced else value).strip()


def without_notes(body):
    match = re.search(r"^##[ \t]+Notes[ \t]*$", body, re.IGNORECASE | re.MULTILINE)
    return body[: match.start()].rstrip() + "\n" if match else body.strip() + "\n"


def relative_path(value, field):
    if not isinstance(value, str) or not value:
        raise TicketError(f"{field} entries must be nonempty strings")
    path = Path(value)
    if path.is_absolute() or ".." in path.parts:
        raise TicketError(f"{field} entries must stay inside the workspace: {value}")
    return value


def split_spec(value):
    value = relative_path(value, "spec")
    path, separator, heading = value.partition("#")
    return path, heading if separator else None


def spec_text(workspace, value):
    path, heading = split_spec(value)
    source = Path(workspace) / path
    try:
        text = source.read_text(encoding="utf-8")
    except OSError as error:
        raise TicketError(f"cannot read served spec part {value}: {error}") from error
    if heading is None:
        return text
    match = re.search(
        rf"^#+[ \t]+{re.escape(heading)}[ \t]*$",
        text,
        flags=re.IGNORECASE | re.MULTILINE,
    )
    if match is None:
        raise TicketError(f"spec part {value} has no heading {heading}")
    level = len(text[match.start() :].split(" ", 1)[0])
    following = re.search(
        rf"^#{{1,{level}}}[ \t]+", text[match.end() :], flags=re.MULTILINE
    )
    end = match.end() + following.start() if following else len(text)
    return text[match.start() : end]


def content_hash(content):
    return hashlib.sha256(content).hexdigest()


def spec_fingerprints(workspace, parts):
    return {
        part: content_hash(spec_text(workspace, part).encode("utf-8"))
        for part in sorted(parts)
    }


def split_touch(value):
    value = relative_path(value, "touches")
    repository, separator, path = value.partition(":")
    if not separator or not repository or not path:
        raise TicketError(f"touch {value!r} must have the form repository:path")
    relative_path(path, "touch path")
    if Path(path).is_absolute() or repository in {"", ".", ".."}:
        raise TicketError(f"invalid touch {value}")
    return repository, path


def touch_fingerprints(touches, targets, reader):
    result = {}
    for touch in sorted(touches):
        repository, path = split_touch(touch)
        if repository not in targets:
            raise TicketError(f"no target branch is known for {repository}")
        content = reader(repository, path, targets[repository])
        result[touch] = None if content is None else content_hash(content)
    return result


def changed_keys(planned, current):
    if not isinstance(planned, dict):
        return sorted(current)
    return sorted(
        key
        for key in set(planned) | set(current)
        if planned.get(key, "<absent>") != current.get(key, "<absent>")
    )


def claim_expired(data, now=None):
    claim = data.get("claim")
    if not isinstance(claim, dict):
        return False
    try:
        renewed = float(claim["renewed"])
    except (KeyError, TypeError, ValueError):
        return True
    return (now or time.time()) - renewed >= CLAIM_EXPIRY


class Ticket:
    def __init__(self, path):
        self.path = Path(path)
        try:
            text = self.path.read_text(encoding="utf-8")
        except OSError as error:
            raise TicketError(f"cannot read ticket {path}: {error}") from error
        self.data, self.body = parse_document(text, path)
        if not self.data.get("id"):
            self.data["id"] = self.path.stem

    @property
    def id(self):
        return self.data["id"]

    @property
    def status(self):
        return self.data.get("status", "open")

    @property
    def title(self):
        match = re.search(r"^#[ \t]+(.+)$", self.body, re.MULTILINE)
        return match.group(1).strip() if match else self.id

    @property
    def priority(self):
        value = self.data.get("priority", 2)
        return value if isinstance(value, int) else 2

    @property
    def dependencies(self):
        value = self.data.get("deps", [])
        if not isinstance(value, list) or not all(
            isinstance(item, str) for item in value
        ):
            raise TicketError(f"{self.id} has invalid dependencies")
        return value

    @property
    def spec(self):
        value = self.data.get("spec")
        if value is None:
            value = section_list(self.body, "Spec parts", "Spec")
        if not isinstance(value, list):
            raise TicketError(f"{self.id} has invalid spec parts")
        return value

    @property
    def touches(self):
        value = self.data.get("touches")
        if value is None:
            value = section_list(self.body, "Touches")
        if not isinstance(value, list):
            raise TicketError(f"{self.id} has invalid Touches")
        for touch in value:
            split_touch(touch)
        return sorted(value)

    @property
    def check(self):
        value = self.data.get("check")
        if value is None:
            value = check_section(self.body)
        # An unquoted `check: true` reads as a truth value.
        if isinstance(value, bool):
            value = str(value).lower()
        if not isinstance(value, str) or not value.strip():
            raise TicketError(f"{self.id} has no Check command")
        return value

    @property
    def goal(self):
        return section(self.body, "Goal") or self.title

    @property
    def notes(self):
        return section(self.body, "Notes")

    @property
    def role(self):
        return self.data.get("role", "writer")

    @property
    def kind(self):
        return str(self.data.get("kind", self.data.get("type", "task")))

    @property
    def targets(self):
        value = self.data.get("targets", {})
        if not isinstance(value, dict):
            raise TicketError(f"{self.id} has invalid targets")
        return value

    def repositories(self):
        return sorted({split_touch(touch)[0] for touch in self.touches})

    def append_note(self, text):
        text = " ".join(str(text).splitlines()).strip()
        if not text:
            return
        notes = section(self.body, "Notes")
        entry = f"**{utc_now()}** {text}"
        self.body = without_notes(self.body)
        self.body += f"\n## Notes\n\n{notes + chr(10) if notes else ''}{entry}\n"

    def save(self):
        self.data["id"] = self.id
        atomic_write(self.path, serialise_document(self.data, self.body))


class Workspace:
    def __init__(self, root):
        self.root = Path(root).resolve()
        self.directory = self.root / "tickets"
        self.done = self.directory / "done"
        self.state = self.root / "agentq"
        self.locks = self.state / "locks"
        self.configuration = load_json(self.root / ".agents" / "agentq.json", {})
        if not isinstance(self.configuration, dict):
            raise TicketError(".agents/agentq.json must contain an object")
        self.done.mkdir(parents=True, exist_ok=True)

    @contextmanager
    def claim_lock(self):
        with file_lock(self.locks / "claims.lock"):
            yield

    @contextmanager
    def merge_lock(self):
        with file_lock(self.locks / "merge.lock"):
            yield

    def tickets(self):
        return [
            Ticket(path)
            for path in sorted(self.directory.glob("*.md"))
            if path.is_file()
        ]

    def closed_heads(self):
        return [Ticket(path) for path in sorted(self.done.glob("*.md"))]

    def get(self, identifier, include_done=False):
        tickets = self.tickets() + (self.closed_heads() if include_done else [])
        exact = [ticket for ticket in tickets if ticket.id == identifier]
        matches = exact or [ticket for ticket in tickets if identifier in ticket.id]
        if not matches:
            raise TicketError(f"ticket {identifier!r} was not found in {self.root}")
        if len(matches) != 1:
            raise TicketError(f"ticket identifier {identifier!r} is ambiguous")
        return matches[0]

    def update(self, identifier, function):
        with self.claim_lock():
            ticket = self.get(identifier)
            result = function(ticket)
            ticket.save()
            return result

    def dependency_errors(self):
        tickets = self.tickets()
        known = {ticket.id for ticket in tickets}
        known.update(ticket.id for ticket in self.closed_heads())
        return [
            f"{ticket.id} waits for missing ticket {dependency}"
            for ticket in tickets
            for dependency in ticket.dependencies
            if dependency not in known
        ]

    def _dependency_map(self):
        tickets = self.tickets()
        status = {ticket.id: ticket.status for ticket in tickets}
        status.update({ticket.id: "closed" for ticket in self.closed_heads()})
        return tickets, status

    @staticmethod
    def overlaps(left, right):
        """Whether two tickets may change the same file: a folder covers everything in it."""
        ends = lambda ticket: [touch.rstrip("/") + "/" for touch in ticket.touches]
        return any(a.startswith(b) or b.startswith(a) for a in ends(left) for b in ends(right))

    def ready(self):
        tickets, statuses = self._dependency_map()
        active = [ticket for ticket in tickets if ticket.status == "in_progress"]
        errors = self.dependency_errors()
        ready = []
        for ticket in tickets:
            if ticket.status != "open":
                continue
            if ticket.data.get("failed") or ticket.data.get("replan"):
                continue
            # Written but not planned yet; `agentq replan` stamps these.
            if "touch-hashes" not in ticket.data:
                continue
            if any(ticket.id in error for error in errors):
                continue
            if any(
                statuses.get(dependency) != "closed"
                for dependency in ticket.dependencies
            ):
                continue
            if any(self.overlaps(ticket, other) for other in active):
                continue
            ready.append(ticket)
        return sorted(
            ready,
            key=lambda ticket: (
                ticket.priority,
                ticket.data.get("created", ""),
                ticket.id,
            ),
        )

    def approved(self):
        return [
            ticket
            for ticket in self.tickets()
            if ticket.status == "in_progress"
            and ticket.data.get("approval")
            and not ticket.data.get("merge-blocked")
        ]

    def expire_claims(self):
        with self.claim_lock():
            for ticket in self.tickets():
                if ticket.status != "in_progress" or not claim_expired(ticket.data):
                    continue
                if ticket.data.get("awaiting-review") or ticket.data.get("approval"):
                    ticket.data.pop("claim", None)
                else:
                    holder = ticket.data.get("claim", {}).get("holder", "unknown")
                    ticket.data.pop("claim", None)
                    ticket.data["status"] = "open"
                    ticket.append_note(
                        f"Claim held by {holder} expired; the saved session remains resumable."
                    )
                ticket.save()

    def claim(self, identifier, holder):
        with self.claim_lock():
            ticket = self.get(identifier)
            if ticket.status != "open":
                return None
            if ticket.data.get("failed") or ticket.data.get("replan"):
                return None
            _, statuses = self._dependency_map()
            if any(
                statuses.get(dependency) != "closed"
                for dependency in ticket.dependencies
            ):
                return None
            active = [
                other
                for other in self.tickets()
                if other.status == "in_progress" and other.id != ticket.id
            ]
            if any(self.overlaps(ticket, other) for other in active):
                return None
            now = time.time()
            ticket.data["status"] = "in_progress"
            ticket.data["claim"] = {
                "holder": holder,
                "renewed": now,
                "since": now,
            }
            ticket.data["holder"] = holder
            ticket.data["claimed-at"] = utc_now()
            ticket.save()
            return ticket

    def renew(self, identifier, holder):
        with self.claim_lock():
            ticket = self.get(identifier)
            claim = ticket.data.get("claim", {})
            if claim.get("holder") != holder or claim_expired(ticket.data):
                return False
            claim["renewed"] = time.time()
            ticket.data["claim"] = claim
            ticket.save()
            return True

    def release(self, identifier, holder, outcome, note=None):
        with self.claim_lock():
            ticket = self.get(identifier)
            claim = ticket.data.get("claim", {})
            if claim.get("holder") != holder:
                raise TicketError(f"{identifier} is no longer held by this session")
            ticket.data.pop("claim", None)
            if outcome == "review":
                ticket.data["awaiting-review"] = True
            else:
                ticket.data["status"] = "open"
                if outcome == "failed":
                    ticket.data["failed"] = True
                elif outcome == "replan":
                    ticket.data["replan"] = True
            if note:
                ticket.append_note(note)
            ticket.save()

    def stamp(self, ticket, spec_hashes, touch_hashes):
        ticket.data["spec-hashes"] = spec_hashes
        ticket.data["touch-hashes"] = touch_hashes
        ticket.data["planned-at"] = utc_now()
        ticket.save()

    def close(self, identifier, merged_hashes, merged_commits):
        with self.claim_lock():
            ticket = self.get(identifier)
            head = {
                key: value for key, value in ticket.data.items() if key in HEAD_FIELDS
            }
            head["status"] = "closed"
            head["merged-at"] = tickets_time = utc_now()
            head["merged-commits"] = merged_commits
            head["merged-hashes"] = merged_hashes
            destination = self.done / f"{ticket.id}.md"
            atomic_write(
                destination,
                serialise_document(head, without_notes(ticket.body)),
            )
            ticket.path.unlink()
            return destination, tickets_time


class FirstTryStats:
    def __init__(self, root):
        self.path = Path(root) / "agentq" / "first-try.json"
        self.lock = Path(root) / "agentq" / "locks" / "stats.lock"

    def record(self, kind, passed):
        with file_lock(self.lock):
            document = load_json(self.path, {})
            entry = document.setdefault(
                kind, {"attempts": 0, "notified": False, "passes": 0}
            )
            entry["attempts"] += 1
            entry["passes"] += int(bool(passed))
            rate = entry["passes"] / entry["attempts"]
            notify = rate < 0.5 and not entry["notified"]
            entry["notified"] = rate < 0.5
            entry["pass-rate"] = rate
            save_json(self.path, document)
            return dict(entry), notify

    def all(self):
        return load_json(self.path, {})


def create_ticket(workspace, ticket_command, title, data, body):
    environment = dict(os.environ)
    environment["TICKETS_DIR"] = str(workspace.directory)
    result = subprocess.run(
        [ticket_command, "create", title],
        cwd=workspace.root,
        env=environment,
        capture_output=True,
        check=False,
        text=True,
    )
    if result.returncode != 0:
        raise TicketError(
            f"tk create failed: {(result.stderr or result.stdout).strip()}"
        )
    identifier = result.stdout.strip().splitlines()[-1]
    ticket = workspace.get(identifier)
    ticket.data.update(data)
    ticket.body = body.strip() + "\n"
    ticket.save()
    return ticket
