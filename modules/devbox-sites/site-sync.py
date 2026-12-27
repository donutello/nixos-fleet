import argparse
import asyncio
import contextlib
import ctypes
import datetime
import fcntl
import grp
import json
import os
import pwd
import re
import shlex
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path, PurePosixPath

# An account can't be called by a number alone.
NAME = re.compile(r"(?![0-9]+$)[a-z0-9]+(-[a-z0-9]+)*")
ACCOUNT = re.compile(r"[a-z0-9][a-z0-9_-]*")
REPOSITORY = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
DURATION = re.compile(r"([1-9][0-9]*)([smhdw])")
STABLE_ACCOUNT = re.compile(
    r"(?:github|forgejo)-[0-9]+|kanidm-[0-9a-f]{8}-[0-9a-f]{4}-"
    r"[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
)
IMAGE_ID = re.compile(r"(?:sha256:)?[0-9a-f]{64}")
ROOT = Path("/var/lib/agent-sites")
PUSHED = ROOT / "pushed"
KEPT = ROOT / "kept"
IMAGES = ROOT / "images"
INCOMING = ROOT / "incoming"
RUNS = Path("/run/agent-sites")
# The box's own programs; the wrappers hold newuidmap, which rootless Podman needs.
SYSTEM_PATH = "/run/wrappers/bin:/run/current-system/sw/bin"
WEEK = 7 * 86400
IDLE_SECONDS = 15 * 60
PR_SET_NO_NEW_PRIVS = 38
START_TIMEOUT_SECONDS = 10


class Error(Exception):
    pass


def run(args, check=True, input=None, env=None, cwd=None):
    result = subprocess.run(
        args, text=True, input=input, capture_output=True, env=env, cwd=cwd
    )
    if check and result.returncode:
        detail = result.stderr.strip() or result.stdout.strip()
        raise Error(f"{args[0]}: {detail}")
    return result


def valid_name(name):
    return isinstance(name, str) and len(name) <= 63 and NAME.fullmatch(name)


def site_account(name):
    """The site's own Unix account, or None before its first push. Others in the box, root's among them, are no site's."""
    try:
        account = pwd.getpwnam(name)
    except KeyError:
        return None
    if account.pw_dir != str(KEPT / name):
        raise Error(f"{name} is an account of the sites box, not a site's")
    return account


def valid_account(name):
    return isinstance(name, str) and len(name) <= 63 and ACCOUNT.fullmatch(name)


def valid_stable_account(name):
    return isinstance(name, str) and STABLE_ACCOUNT.fullmatch(name) is not None


def valid_viewer_request(value):
    if valid_stable_account(value):
        return True
    if not isinstance(value, str) or len(value) > 256:
        return False
    if ":" not in value:
        return valid_account(value)
    kind, name = value.split(":", 1)
    return (
        kind in {"forgejo", "github", "kanidm"}
        and bool(name)
        and not any(character.isspace() for character in name)
        and all(character.isalnum() or character in "_.-" for character in name)
    )


def valid_repository(value):
    return isinstance(value, str) and REPOSITORY.fullmatch(value) is not None


def load(path, default):
    try:
        return json.loads(path.read_text())
    except FileNotFoundError:
        return default
    except (OSError, json.JSONDecodeError) as error:
        raise Error(f"cannot read {path}: {error}")


def atomic(path, data, mode=0o600, group=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".sync-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, mode)
        if group:
            os.chown(temporary, 0, grp.getgrnam(group).gr_gid)
        elif os.geteuid() == 0:
            # Root changes the register too, which the box's login has to go on reading.
            folder = path.parent.stat()
            os.chown(temporary, folder.st_uid, folder.st_gid)
        os.replace(temporary, path)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def save_json(path, value, mode=0o600):
    atomic(path, (json.dumps(value, indent=2, sort_keys=True) + "\n").encode(), mode)


def register(path):
    value = load(path, {})
    if not isinstance(value, dict):
        raise Error("the sites register is not an object")
    return value


def change_register(path, function):
    lock = path.with_suffix(".lock")
    with lock.open("a+") as stream:
        os.chmod(lock, 0o600)
        fcntl.flock(stream, fcntl.LOCK_EX)
        value = register(path)
        result = function(value)
        save_json(path, value)
        return result


def lifetime(value):
    match = DURATION.fullmatch(value)
    if not match:
        raise Error("a lifetime is a positive integer followed by s, m, h, d or w")
    amount, unit = match.groups()
    return int(amount) * {"s": 1, "m": 60, "h": 3600, "d": 86400, "w": WEEK}[unit]


def shown(site):
    end = site.get("end")
    return {
        "active": site.get("active", False),
        "address": f"https://{site['name']}.{site['domain']}",
        "awake": site.get("awake", False),
        "deployment": site.get("deployment"),
        "end": None
        if end is None
        else datetime.datetime.fromtimestamp(
            end, datetime.timezone.utc
        ).isoformat(),
        "forge": site.get("forge"),
        "image": site.get("image", False),
        "port": site.get("port"),
        "public": site.get("public", False),
        "repository": site.get("repository"),
        "source": site.get("source", ""),
        "viewers": site.get("viewerRequests", []),
    }


def replace_tree(target, source):
    old = target.with_name(f".{target.name}-old-{uuid.uuid4().hex}")
    existed = target.exists()
    if existed:
        os.replace(target, old)
    os.replace(source, target)
    if existed:
        shutil.rmtree(old)


def incoming_directory(name):
    return INCOMING / f"{name}.dir"


def incoming_image(name):
    return INCOMING / f"{name}.tar"


class Archive:
    """Standard input, remembering how it ended: a tar archive's last 1024 bytes are zeros."""

    def __init__(self):
        self.end = b""

    def read(self, size):
        data = sys.stdin.buffer.read(size)
        self.end = (self.end + data)[-1024:]
        return data

    def complete(self):
        while self.read(1 << 20):
            pass
        return self.end == bytes(1024)


def receive_directory(name):
    INCOMING.mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=f".{name}-", dir=INCOMING))
    previous_umask = os.umask(0o077)
    try:
        pushed = Archive()
        with tarfile.open(fileobj=pushed, mode="r|") as archive:
            for member in archive:
                relative = PurePosixPath(member.name)
                if relative == PurePosixPath("."):
                    continue
                if relative.is_absolute() or ".." in relative.parts:
                    raise Error("unsafe path in pushed archive")
                output = staging.joinpath(*relative.parts)
                if member.isdir():
                    output.mkdir(parents=True, exist_ok=True)
                    output.chmod(0o700)
                elif member.isfile():
                    output.parent.mkdir(parents=True, exist_ok=True)
                    source = archive.extractfile(member)
                    if source is None:
                        raise Error("unreadable file in pushed archive")
                    with output.open("xb") as stream:
                        shutil.copyfileobj(source, stream)
                    output.chmod(0o700 if member.mode & 0o100 else 0o600)
                else:
                    raise Error("only files and directories may be pushed")
        if not pushed.complete():
            raise Error("the push broke off before its end; push again")
        staging.chmod(0o700)
        replace_tree(incoming_directory(name), staging)
        with contextlib.suppress(FileNotFoundError):
            incoming_image(name).unlink()
    finally:
        os.umask(previous_umask)
        shutil.rmtree(staging, ignore_errors=True)


def receive_image(name):
    INCOMING.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=f".{name}-", dir=INCOMING)
    try:
        with os.fdopen(fd, "wb") as stream:
            shutil.copyfileobj(sys.stdin.buffer, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(temporary, 0o600)
        os.replace(temporary, incoming_image(name))
        shutil.rmtree(incoming_directory(name), ignore_errors=True)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def free_port(sites, low, high, own):
    used = {
        site.get("port")
        for name, site in sites.items()
        if name != own and isinstance(site, dict) and site.get("active")
    }
    return next((port for port in range(low, high + 1) if port not in used), None)


def repository_project(repository):
    project = repository.split("/", 1)[1].lower()
    if not valid_name(project):
        raise Error("the repository's project name is not a valid site label")
    return project


def forward_agent_request(name):
    # A web connection wakes a sleeping site; holding it keeps the site up until the answer is through.
    awake = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        awake.connect(str(RUNS / name / "web.sock"))
        deadline = time.monotonic() + START_TIMEOUT_SECONDS + 5
        while True:
            try:
                connection.connect(str(RUNS / name / "agent.sock"))
                break
            except (ConnectionRefusedError, FileNotFoundError, PermissionError):
                if time.monotonic() > deadline:
                    raise Error("the site did not open its agent channel") from None
                time.sleep(0.1)
        while data := sys.stdin.buffer.read(65536):
            connection.sendall(data)
        # The request says "Connection: close", so the site ends the answer by closing. Closing this side's half already
        # here would make uvicorn drop the request unanswered.
        while data := connection.recv(65536):
            sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
    finally:
        connection.close()
        awake.close()


def check_site(name):
    """Opens the site's first page, which starts it if it sleeps, and returns the answer with what the site printed."""
    status, deadline = None, time.monotonic() + 2 * START_TIMEOUT_SECONDS
    while status is None and time.monotonic() < deadline:
        connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        connection.settimeout(2 * START_TIMEOUT_SECONDS)
        try:
            # Right after a first push the listener isn't there yet.
            connection.connect(str(RUNS / name / "web.sock"))
            connection.sendall(b"GET / HTTP/1.1\r\nHost: check\r\nConnection: close\r\n\r\n")
            first = connection.makefile("rb").readline().split()
            status = int(first[1]) if len(first) > 1 and first[0].startswith(b"HTTP/") else 0
        except (ConnectionRefusedError, FileNotFoundError, PermissionError):
            time.sleep(0.5)
        except (OSError, ValueError):
            status = 0
        finally:
            connection.close()
    log = subprocess.run(
        ["journalctl", "--unit", f"agent-site@{name}", "--since", "-1h", "--lines", "40", "--output", "cat", "--quiet"],
        capture_output=True,
        text=True,
    )
    return {"log": log.stdout.splitlines() or log.stderr.splitlines(), "name": name, "status": status or None}


def box(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--admin", required=True)
    parser.add_argument("--domain", required=True)
    parser.add_argument("--forge", choices=("forgejo", "github"))
    parser.add_argument("--owner", required=True)
    parser.add_argument("--port-from", required=True, type=int)
    parser.add_argument("--port-to", required=True, type=int)
    parser.add_argument("--register", required=True, type=Path)
    parser.add_argument("--repository")
    parser.add_argument("--reserved", required=True, type=Path)
    args = parser.parse_args(argv)
    if not valid_account(args.owner):
        raise Error("invalid key owner")
    if bool(args.repository) != bool(args.forge):
        raise Error("a deploy key must specify both forge and repository")
    if args.repository and not valid_repository(args.repository):
        raise Error("invalid deploy-key repository")
    reserved = set(load(args.reserved, []))
    words = shlex.split(os.environ.get("SSH_ORIGINAL_COMMAND", ""))
    if not words:
        raise Error("this login accepts only site commands")
    action, words = words[0], words[1:]

    if action == "agent" and len(words) == 1:
        if args.repository:
            raise Error("a repository deploy key cannot use the agent channel")
        site = register(args.register).get(words[0], {})
        if (
            not isinstance(site, dict)
            or site.get("owner") != args.owner
            or not site.get("active")
            or site.get("remove")
            or (site.get("end") is not None and site["end"] <= time.time())
        ):
            raise Error("no such running site owned by this person")
        forward_agent_request(words[0])
        return

    if action == "check" and len(words) == 1:
        site = register(args.register).get(words[0], {})
        if (
            not isinstance(site, dict)
            or site.get("owner") != args.owner
            or (args.repository and site.get("repository") != args.repository)
            or not site.get("active")
            or site.get("remove")
        ):
            raise Error("no such running site owned by this person")
        print(json.dumps(check_site(words[0])))
        return

    if action == "list" and not words:
        sites = register(args.register)
        own = []
        for name, site in sorted(sites.items()):
            if (
                not isinstance(site, dict)
                or site.get("owner") != args.owner
                or site.get("remove")
            ):
                continue
            if args.repository and site.get("repository") != args.repository:
                continue
            own.append(shown({**site, "domain": args.domain, "name": name}))
        print(json.dumps({"sites": own, "taken": sorted(reserved | set(sites))}))
        return

    if action == "db" and len(words) == 1:
        if args.repository:
            raise Error("a repository deploy key cannot open a database shell")
        site = register(args.register).get(words[0], {})
        if (
            not isinstance(site, dict)
            or site.get("owner") != args.owner
            or not site.get("active")
            or site.get("remove")
        ):
            raise Error("no such running site owned by this person")
        # psql can start any program, so it runs as the site's own user, who has nothing but this site.
        os.execv("/run/wrappers/bin/sudo", ["sudo", "-n", args.admin, "db", words[0]])

    command = argparse.ArgumentParser(add_help=False)
    command.add_argument("name")
    command.add_argument("--awake", action="store_true")
    command.add_argument("--for", dest="duration")
    command.add_argument("--forge", dest="requested_forge", choices=("forgejo", "github"))
    command.add_argument("--keep", action="store_true")
    command.add_argument("--main", action="store_true")
    command.add_argument("--preview", type=int)
    command.add_argument("--repository", dest="requested_repository")
    command.add_argument("--viewer", action="append")
    public = command.add_mutually_exclusive_group()
    public.add_argument("--public", dest="public", action="store_true")
    public.add_argument("--private", dest="public", action="store_false")
    command.set_defaults(public=None)
    if action == "push":
        source = command.add_mutually_exclusive_group()
        source.add_argument("--image", action="store_true")
        source.add_argument("--command")
        command.add_argument("--source")
    options = command.parse_args(words)
    name = options.name
    if not valid_name(name) or name in reserved:
        raise Error("invalid or reserved site name")
    site_account(name)
    if options.keep and options.duration:
        raise Error("--keep and --for are mutually exclusive")
    if options.main and options.preview is not None:
        raise Error("--main and --preview are mutually exclusive")
    if options.preview is not None and options.preview < 1:
        raise Error("a preview number must be positive")
    viewers = options.viewer
    if viewers is not None and not all(valid_viewer_request(v) for v in viewers):
        raise Error("invalid viewer account")

    old = register(args.register).get(name)
    if old is not None and not isinstance(old, dict):
        raise Error("the site's register entry is invalid")
    if old is not None and old.get("owner") != args.owner:
        raise Error("that name belongs to another person")
    if old is not None and old.get("remove") and action != "rm":
        raise Error("that site is just being removed; try again in a minute")
    if action != "push" and old is None:
        raise Error("no such site")
    if args.repository and (
        old is None or old.get("repository") != args.repository
    ) and action != "push":
        raise Error("this deploy key cannot change that site")
    if args.repository and action == "push" and not (
        options.main or options.preview is not None
    ):
        raise Error("a repository deploy key accepts only main and preview deploys")

    repository = args.repository or options.requested_repository
    forge = args.forge or options.requested_forge
    if bool(repository) != bool(forge):
        raise Error("a repository deploy needs both --repository and --forge")
    if repository and not valid_repository(repository):
        raise Error("invalid repository")
    if args.repository and options.requested_repository not in (None, args.repository):
        raise Error("the requested repository does not match this deploy key")
    if args.forge and options.requested_forge not in (None, args.forge):
        raise Error("the requested forge does not match this deploy key")

    deployment = None
    if options.main:
        deployment = "main"
    elif options.preview is not None:
        deployment = "preview"
    if deployment and not repository:
        raise Error("main and preview deploys need a repository and forge")
    if deployment:
        project = repository_project(repository)
        expected = project if deployment == "main" else f"{project}-pr{options.preview}"
        if name != expected:
            raise Error(f"this deployment must be named {expected}")
        if deployment == "preview" and options.public is True:
            raise Error("a preview cannot be public")
    if action == "push" and args.repository and old is not None:
        if old.get("repository") not in (None, args.repository):
            raise Error("this deploy key cannot replace another repository's site")

    if action == "push":
        if options.image:
            if options.command or options.source:
                raise Error("an image push takes no command or source directory")
            receive_image(name)
        else:
            if not options.command or not options.source:
                raise Error("a directory push needs --command and --source")
            if "\0" in options.command or "\0" in options.source:
                raise Error("invalid command or source")
            receive_directory(name)

    def update(sites):
        site = dict(sites.get(name, {}))
        if site.get("remove") and action != "rm":
            raise Error("that site is just being removed; try again in a minute")
        site.update(name=name, domain=args.domain, owner=args.owner, remove=False)
        site["revision"] = int(site.get("revision", 0)) + 1
        now = int(time.time())
        if action == "push":
            site["launchRevision"] = int(site.get("launchRevision", 0)) + 1
            site.update(
                active=True,
                awake=bool(options.awake or deployment == "main"),
                deployment=deployment,
                forge=forge,
                image=bool(options.image),
                lastPush=now,
                repository=repository,
            )
            if options.image:
                site.pop("command", None)
                site.pop("source", None)
            else:
                site.update(command=options.command, source=options.source)
            if site.get("port") is None:
                site["port"] = free_port(sites, args.port_from, args.port_to, name)
                if site["port"] is None:
                    raise Error("no site port is free")
            if deployment == "main" or options.keep:
                site["end"] = None
            elif options.duration:
                site["duration"] = lifetime(options.duration)
                site["end"] = now + site["duration"]
            elif site.get("end") is not None or "end" not in site:
                site["end"] = now + site.get("duration", WEEK)
        elif action == "give":
            site.update(active=False, port=None)
        elif action == "rm":
            site.update(active=False, port=None, remove=True)
        elif action == "set":
            if options.awake:
                site["awake"] = True
            if options.keep:
                site["end"] = None
            elif options.duration:
                site["duration"] = lifetime(options.duration)
                site["end"] = now + site["duration"]
        else:
            raise Error("unknown site command")
        if options.public is not None:
            site["public"] = options.public
        if site.get("deployment") == "preview":
            site["public"] = False
        if site.get("deployment") == "main":
            site["end"] = None
            site["awake"] = True
        if viewers is not None:
            site["viewerRequests"] = sorted(set(viewers))
        site.setdefault("public", False)
        site.setdefault("viewerRequests", [])
        site.setdefault("awake", False)
        sites[name] = site
        return shown(site)

    print(json.dumps(change_register(args.register, update)))


def sql(statement, database="postgres", query=False):
    args = [
        "runuser", "-u", "postgres", "--", "psql", "-h", "/run/postgresql",
        "-d", database, "-v", "ON_ERROR_STOP=1",
    ]
    if query:
        args += ["-At"]
    return run(args + ["-c", statement]).stdout.strip()


def ident(name):
    if not valid_name(name):
        raise Error("unsafe database identifier")
    return f'"{name}"'


def role(name):
    if not sql(f"SELECT 1 FROM pg_roles WHERE rolname='{name}'", query=True):
        sql(
            f"CREATE ROLE {ident(name)} LOGIN NOSUPERUSER NOCREATEDB "
            "NOCREATEROLE NOINHERIT"
        )


def ensure_db(name):
    role(name)
    if not sql(f"SELECT 1 FROM pg_database WHERE datname='{name}'", query=True):
        sql(f"CREATE DATABASE {ident(name)} OWNER {ident(name)}")
    # Peer authentication identifies a Unix user; CONNECT still has to exclude other sites.
    for database in (ident(name), "postgres", "template1"):
        sql(f"REVOKE CONNECT ON DATABASE {database} FROM PUBLIC")
    sql(f"GRANT CONNECT ON DATABASE {ident(name)} TO {ident(name)}")


def own_file(path, account, mode, group=None):
    # The site may swap a file of its own for a link at any moment, so both changes go to the one opened here.
    opened = os.open(path, os.O_PATH | os.O_NOFOLLOW)
    try:
        if stat.S_ISLNK(os.fstat(opened).st_mode):
            raise Error(f"{path} is a link")
        os.chown(f"/proc/self/fd/{opened}", account.pw_uid, account.pw_gid if group is None else group)
        os.chmod(f"/proc/self/fd/{opened}", mode)
    finally:
        os.close(opened)


def own_tree(path, account):
    for directory, directories, files in os.walk(path):
        for name in directories:
            own_file(Path(directory, name), account, 0o700)
        for name in files:
            path_mode = Path(directory, name).lstat().st_mode
            own_file(Path(directory, name), account, 0o700 if path_mode & 0o100 else 0o600)
    own_file(path, account, 0o700)


def finalize_push(name, account):
    source = incoming_directory(name)
    if source.exists():
        staging = PUSHED / f".{name}-{uuid.uuid4().hex}"
        os.replace(source, staging)
        own_tree(staging, account)
        replace_tree(PUSHED / name, staging)
    source = incoming_image(name)
    if source.exists():
        target = IMAGES / f"{name}.tar"
        os.replace(source, target)
        own_file(target, account, 0o600)


def runtime_directory(name, account):
    path = RUNS / name / "xdg"
    path.mkdir(parents=True, exist_ok=True)
    own_file(path, account, 0o700)
    return path


def podman_environment(account):
    return {
        "HOME": str(KEPT / account.pw_name),
        "LOGNAME": account.pw_name,
        "PATH": SYSTEM_PATH,
        "TMPDIR": "/var/tmp",
        "USER": account.pw_name,
        "XDG_RUNTIME_DIR": str(runtime_directory(account.pw_name, account)),
    }


def podman_as(name, arguments, check=True):
    account = pwd.getpwnam(name)
    environment = podman_environment(account)
    return run(
        [
            "runuser", "-u", name, "--", "env",
            *[f"{key}={value}" for key, value in environment.items()],
            "podman", *arguments,
        ],
        check,
        # The caller's folder may be closed to the site's account, and Podman then refuses to start.
        cwd=KEPT / name,
    )


def subordinate_ids(name, first, size):
    """Gives an image site the range of user ids its image is unpacked with; it keeps the range, since the files carry it."""
    own = IMAGES / f"{name}.ids"
    taken = {int(path.read_text()) for path in IMAGES.glob("*.ids") if path != own}
    if own.exists():
        start = int(own.read_text())
    else:
        # The box itself has 65536 ids.
        start = next((s for s in range(first, 65536 - size + 1, size) if s not in taken), None)
        if start is None:
            raise Error("no range of user ids is free for another image site")
        own.write_text(str(start))
    for path in (Path("/etc/subuid"), Path("/etc/subgid")):
        line = f"{name}:{start}:{size}"
        lines = path.read_text().splitlines() if path.exists() else []
        if line not in lines:
            lines = [other for other in lines if not other.startswith(f"{name}:")]
            atomic(path, ("\n".join([*lines, line]) + "\n").encode(), 0o644)


def prepare_image(name):
    archive = IMAGES / f"{name}.tar"
    metadata_path = IMAGES / f"{name}.json"
    if not archive.is_file():
        raise Error(f"site {name} has no pushed image archive")
    status = archive.stat()
    digest = f"{status.st_size}-{status.st_mtime_ns}"
    metadata = load(metadata_path, {})
    if metadata.get("archive") == digest and IMAGE_ID.fullmatch(metadata.get("id", "")):
        return metadata["id"]
    loaded = podman_as(name, ["load", "-i", str(archive)])
    references = [
        line.split(":", 1)[1].strip()
        for line in loaded.stdout.splitlines()
        if line.startswith("Loaded image:")
    ]
    if len(references) != 1 or not references[0]:
        raise Error("an image push must contain exactly one image")
    inspected = podman_as(
        name, ["image", "inspect", "--format", "{{.Id}}", references[0]]
    )
    value = inspected.stdout.strip()
    if IMAGE_ID.fullmatch(value) is None:
        raise Error("Podman did not return one immutable image ID")
    save_json(metadata_path, {"archive": digest, "id": value})
    own_file(metadata_path, pwd.getpwnam(name), 0o600)
    # Every push would otherwise leave a whole image behind; one still running is refused and goes at the next push.
    for other in podman_as(name, ["images", "--quiet", "--no-trunc"]).stdout.split():
        if other.removeprefix("sha256:") != value.removeprefix("sha256:"):
            podman_as(name, ["image", "rm", other], False)
    return value


def image_id(name):
    metadata = load(IMAGES / f"{name}.json", {})
    value = metadata.get("id", "")
    if IMAGE_ID.fullmatch(value) is None:
        raise Error(f"site {name} has no loaded image")
    return value


def admin(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--image-cpus", required=True, type=float)
    parser.add_argument("--image-memory", required=True)
    parser.add_argument("--register", required=True, type=Path)
    parser.add_argument("--subordinate-size", required=True, type=int)
    parser.add_argument("--subordinate-start", required=True, type=int)
    parser.add_argument("--front", type=int, help="the host's nginx user, for ensure")
    parser.add_argument("action", choices=["db", "ensure", "start", "restart", "stop", "remove"])
    parser.add_argument("values", nargs="*")
    args = parser.parse_args(argv)
    if len(args.values) != 1 or not valid_name(args.values[0]):
        raise Error("one valid site name is required")
    name = args.values[0]
    account = site_account(name)
    if args.action == "db":
        if account is None:
            raise Error("no such site")
        os.execvp("runuser", [
            "runuser", "-u", name, "--", "env", "-i", f"PATH={os.environ['PATH']}",
            f"TERM={os.environ.get('TERM', 'dumb')}", f"HOME={KEPT / name}", "PGHOST=/run/postgresql",
            f"PGDATABASE={name}", "PGOPTIONS=-c default_transaction_read_only=on", "psql",
        ])

    if args.action == "ensure":
        if args.front is None:
            raise Error("ensure needs --front")
        if account is None:
            run([
                "useradd", "-U", "-r", "-d", str(KEPT / name),
                "-s", "/run/current-system/sw/bin/nologin", name,
            ])
            account = site_account(name)
        (KEPT / name).mkdir(parents=True, exist_ok=True)
        own_file(KEPT / name, account, 0o700)
        directory = RUNS / name
        directory.mkdir(parents=True, exist_ok=True)
        os.chown(directory, account.pw_uid, account.pw_gid)
        # Only the front may reach web.sock through the folder; only the box's login reaches agent.sock too.
        run([
            "setfacl", "--set",
            f"u::rwx,g::---,o::---,u:sites:r-x,u:{args.front}:--x,m::r-x",
            str(directory),
        ])
        finalize_push(name, account)
        ensure_db(name)
        site = register(args.register).get(name, {})
        if site.get("image"):
            subordinate_ids(name, args.subordinate_start, args.subordinate_size)
            runtime_directory(name, account)
            prepare_image(name)
            # The unit holds the limits: the site's account has no control groups for Podman to set them in.
            run([
                "systemctl", "set-property", "--runtime", f"agent-site@{name}.service",
                f"MemoryMax={args.image_memory}", f"CPUQuota={args.image_cpus * 100:g}%",
            ])
    elif args.action in {"start", "restart", "stop"}:
        run(["systemctl", args.action, f"agent-site@{name}.service"])
    else:
        run(["systemctl", "stop", f"agent-site@{name}.service"], False)
        try:
            metadata = load(IMAGES / f"{name}.json", {})
            if metadata.get("id"):
                podman_as(name, ["image", "rm", "-f", metadata["id"]], False)
        except (KeyError, Error):
            pass
        if sql(f"SELECT 1 FROM pg_database WHERE datname='{name}'", query=True):
            sql(f"DROP DATABASE {ident(name)} WITH (FORCE)")
        if sql(f"SELECT 1 FROM pg_roles WHERE rolname='{name}'", query=True):
            sql(f"DROP ROLE {ident(name)}")
        if account is not None:
            run(["userdel", name], False)
            # userdel keeps the group, and the next site of this name couldn't be made.
            run(["groupdel", name], False)
        for path in (PUSHED / name, KEPT / name, RUNS / name, incoming_directory(name)):
            shutil.rmtree(path, ignore_errors=True)
        with contextlib.suppress(FileNotFoundError):
            incoming_image(name).unlink()
        for suffix in (".ids", ".json", ".tar"):
            with contextlib.suppress(FileNotFoundError):
                (IMAGES / f"{name}{suffix}").unlink()
        change_register(args.register, lambda sites: sites.pop(name, None))


def site_environment(site, backend_socket, image=False):
    name = site["name"]
    environment = {
        "PATH": SYSTEM_PATH,
        "HOME": str(KEPT / name),
        "DATABASE_URL": f"postgresql:///{name}?host=/run/postgresql",
        "PGHOST": "/run/postgresql",
        "PGUSER": name,
        "PGDATABASE": name,
        "SITE_AGENT_SOCKET": str(RUNS / name / "agent.sock"),
        "SITE_DATA_DIR": "/site-data" if image else str(KEPT / name),
        "SITE_NAME": name,
        "SITE_OWNER": site["owner"],
        "SITE_PORT": str(site["port"]),
        "SITE_PUBLIC": str(int(site.get("public", False))),
        "SITE_SOCKET": str(backend_socket),
        "SITE_VIEWERS": json.dumps(site.get("viewerRequests", [])),
        "TMPDIR": "/tmp",
    }
    if image:
        environment["XDG_RUNTIME_DIR"] = str(
            runtime_directory(name, pwd.getpwnam(name))
        )
    else:
        # A Python that uv downloads doesn't run here.
        environment.update(UV_PYTHON_DOWNLOADS="never", UV_PYTHON_PREFERENCE="only-system")
    return environment


def kill_leftovers():
    """Kills what else is left in the site's unit: without a process namespace Podman can't find an image's children."""
    group = Path("/proc/self/cgroup").read_text().strip().rpartition("::")[2]
    if "agent-site@" not in group:
        return
    for pid in Path(f"/sys/fs/cgroup{group}/cgroup.procs").read_text().split():
        if int(pid) != os.getpid():
            with contextlib.suppress(ProcessLookupError):
                os.kill(int(pid), signal.SIGKILL)


def demote(name, image):
    account = pwd.getpwnam(name)
    libc = ctypes.CDLL(None, use_errno=True)

    def change_user():
        # Podman needs newuidmap, which gains privileges; no other site may.
        if not image and libc.prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0):
            raise OSError(ctypes.get_errno(), "prctl")
        os.initgroups(name, account.pw_gid)
        os.setgid(account.pw_gid)
        os.setuid(account.pw_uid)

    return change_user


class Supervisor:
    def __init__(self, site, register_path):
        self.site = site
        self.register_path = register_path
        self.next_start = 0.0
        self.name = site["name"]
        self.account = pwd.getpwnam(self.name)
        self.run_directory = RUNS / self.name
        self.web_socket = self.run_directory / "web.sock"
        self.backend_socket = self.run_directory / "server.sock"
        self.agent_socket = self.run_directory / "agent.sock"
        self.process = None
        self.connections = 0
        self.idle_since = None
        self.start_lock = asyncio.Lock()
        self.stopping = asyncio.Event()

    async def start_backend(self):
        if self.process is not None and self.process.returncode is None:
            return
        for path in (self.backend_socket, self.agent_socket):
            with contextlib.suppress(FileNotFoundError):
                path.unlink()
        environment = site_environment(
            self.site, self.backend_socket, self.site.get("image", False)
        )
        if self.site.get("image"):
            arguments = [
                "podman", "run", "--pull=never", "--rm", "--network=pasta",
                # Root in there is the site's own account, the only one that may use its folder, socket and database.
                "--userns=host", "--user=0:0", "--name", f"agent-site-{self.name}",
                # The kernel refuses a new /proc in the box, whose own is partly masked.
                "--pid=host",
                "--volume", f"{KEPT / self.name}:/site-data:rw",
                "--volume", f"{self.run_directory}:{self.run_directory}:rw",
                "--volume", "/run/postgresql:/run/postgresql:rw",
            ]
            arguments.extend(
                item
                for key, value in environment.items()
                if key not in {"PATH", "HOME", "TMPDIR", "XDG_RUNTIME_DIR"}
                for item in ("--env", f"{key}={value}")
            )
            arguments.append(image_id(self.name))
            cwd = KEPT / self.name
        else:
            arguments = ["/run/current-system/sw/bin/sh", "-c", self.site["command"]]
            cwd = PUSHED / self.name
        self.process = await asyncio.create_subprocess_exec(
            *arguments,
            cwd=cwd,
            env=environment,
            preexec_fn=demote(self.name, self.site.get("image", False)),
            start_new_session=True,
        )
        self.idle_since = time.monotonic()

    async def wait_until_ready(self):
        deadline = time.monotonic() + START_TIMEOUT_SECONDS
        while time.monotonic() < deadline:
            if self.process is None or self.process.returncode is not None:
                raise Error("the site process exited before accepting connections")
            try:
                reader, writer = await asyncio.open_unix_connection(str(self.backend_socket))
            except OSError:
                await asyncio.sleep(0.05)
            else:
                writer.close()
                await writer.wait_closed()
                return
        raise Error("the site did not start within ten seconds")

    def secure_agent_socket(self):
        try:
            mode = self.agent_socket.lstat().st_mode
        except FileNotFoundError:
            return
        if not stat.S_ISSOCK(mode):
            return
        with contextlib.suppress(FileNotFoundError):
            own_file(self.agent_socket, self.account, 0o660, grp.getgrnam("sites").gr_gid)

    async def ensure_started(self):
        async with self.start_lock:
            await self.start_backend()
            await self.wait_until_ready()
            self.secure_agent_socket()

    async def proxy(self, reader, writer):
        try:
            backend_reader, backend_writer = await asyncio.open_unix_connection(
                str(self.backend_socket)
            )
        except OSError:
            writer.close()
            await writer.wait_closed()
            return

        async def copy(source, destination):
            try:
                while data := await source.read(65536):
                    destination.write(data)
                    await destination.drain()
            finally:
                with contextlib.suppress(OSError, RuntimeError):
                    destination.close()

        tasks = [
            asyncio.create_task(copy(reader, backend_writer)),
            asyncio.create_task(copy(backend_reader, writer)),
        ]
        done, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for task in pending:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        for task in done:
            with contextlib.suppress(asyncio.CancelledError):
                task.result()

    async def handle(self, reader, writer):
        self.connections += 1
        self.idle_since = None
        try:
            await self.ensure_started()
            await self.proxy(reader, writer)
        except (Error, OSError) as error:
            print(f"agent-site {self.name}: {error}", file=sys.stderr)
            with contextlib.suppress(OSError):
                writer.write(
                    b"HTTP/1.1 503 Service Unavailable\r\n"
                    b"Content-Length: 0\r\nConnection: close\r\n\r\n"
                )
                await writer.drain()
        finally:
            self.connections -= 1
            if self.connections == 0:
                self.idle_since = time.monotonic()
            writer.close()
            with contextlib.suppress(OSError):
                await writer.wait_closed()

    def signal_backend(self, process, number):
        # The command is a shell line, so the program that serves is often the shell's child.
        with contextlib.suppress(ProcessLookupError):
            if self.site.get("image"):
                process.send_signal(number)
            else:
                os.killpg(process.pid, number)

    async def stop_backend(self):
        # A start while the old one is still going would be removed and killed with it.
        async with self.start_lock:
            process = self.process
            self.process = None
            if process is not None:
                if process.returncode is None:
                    self.signal_backend(process, signal.SIGTERM)
                    with contextlib.suppress(TimeoutError):
                        await asyncio.wait_for(process.wait(), timeout=10)
                self.signal_backend(process, signal.SIGKILL)
                await process.wait()
            if self.site.get("image"):
                podman_as(self.name, ["rm", "-f", f"agent-site-{self.name}"], False)
                kill_leftovers()
            for path in (self.backend_socket, self.agent_socket):
                with contextlib.suppress(FileNotFoundError):
                    path.unlink()

    async def idle_watch(self):
        while not self.stopping.is_set():
            if self.process is not None and self.process.returncode is not None:
                await self.stop_backend()
                self.idle_since = time.monotonic()
            self.secure_agent_socket()
            # `site set` changes these without a new launch; the program itself sees them at its next start.
            with contextlib.suppress(Error):
                current = register(self.register_path).get(self.name, {})
                for key in ("awake", "public", "viewerRequests"):
                    if key in current:
                        self.site[key] = current[key]
            if self.site.get("awake") and self.process is None and time.monotonic() >= self.next_start:
                self.next_start = time.monotonic() + 60
                try:
                    await self.ensure_started()
                except (Error, OSError) as error:
                    print(f"agent-site {self.name}: {error}", file=sys.stderr)
            if (
                not self.site.get("awake")
                and self.process is not None
                and self.connections == 0
                and self.idle_since is not None
                and time.monotonic() - self.idle_since >= IDLE_SECONDS
            ):
                await self.stop_backend()
            try:
                await asyncio.wait_for(self.stopping.wait(), timeout=5)
            except TimeoutError:
                pass

    async def serve(self):
        for path in (self.web_socket, self.backend_socket, self.agent_socket):
            with contextlib.suppress(FileNotFoundError):
                path.unlink()
        server = await asyncio.start_unix_server(
            self.handle, path=str(self.web_socket)
        )
        # Directory permissions limit this socket to the site, its box login and the front proxy.
        os.chown(self.web_socket, self.account.pw_uid, self.account.pw_gid)
        self.web_socket.chmod(0o666)
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGINT, signal.SIGTERM):
            loop.add_signal_handler(sig, self.stopping.set)
        watcher = asyncio.create_task(self.idle_watch())
        try:
            async with server:
                await self.stopping.wait()
        finally:
            server.close()
            await server.wait_closed()
            watcher.cancel()
            await asyncio.gather(watcher, return_exceptions=True)
            await self.stop_backend()
            with contextlib.suppress(FileNotFoundError):
                self.web_socket.unlink()


def launch(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument("--register", required=True, type=Path)
    parser.add_argument("name")
    args = parser.parse_args(argv)
    site = register(args.register).get(args.name, {})
    if (
        not valid_name(args.name)
        or not isinstance(site, dict)
        or not site.get("active")
        or site.get("remove")
    ):
        return
    if site.get("end") is not None and site["end"] <= time.time():
        return
    if site_account(args.name) is None:
        raise Error(f"site {args.name} has no account yet")
    asyncio.run(
        Supervisor(
            {**site, "name": args.name}, args.register
        ).serve()
    )


def notice(path, text, transaction):
    values = dict(
        line.split("=", 1)
        for line in path.read_text().splitlines()
        if "=" in line and not line.startswith("#")
    )
    server = values["DEVBOX_NOTIFY_HOMESERVER"].rstrip("/")
    if urllib.parse.urlsplit(server).scheme != "https":
        raise Error("the notices homeserver must use HTTPS")
    token = values["DEVBOX_NOTIFY_TOKEN"]
    if not token:
        raise Error("the notices token is empty")

    def request(method, path, body):
        req = urllib.request.Request(
            server + path,
            data=json.dumps(body).encode(),
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
            },
            method=method,
        )
        with urllib.request.urlopen(req, timeout=15) as response:
            return json.load(response)

    room = urllib.parse.quote(values["DEVBOX_NOTIFY_ROOM"], safe="")
    joined = request("POST", f"/_matrix/client/v3/join/{room}", {})
    room = urllib.parse.quote(joined["room_id"], safe="")
    request(
        "PUT",
        f"/_matrix/client/v3/rooms/{room}/send/m.room.message/{transaction}",
        {"msgtype": "m.text", "body": text},
    )


def checked(name, site, reserved, low, high, domain):
    if not isinstance(site, dict) or not valid_name(name) or name in reserved:
        return None
    if not valid_account(site.get("owner")):
        return None
    image = site.get("image") is True
    if not image and not isinstance(site.get("command"), str):
        return None
    viewers = site.get("viewerRequests", [])
    if not isinstance(viewers, list) or not all(
        valid_viewer_request(viewer) for viewer in viewers
    ):
        return None
    repository = site.get("repository")
    forge = site.get("forge")
    if repository is not None and (
        not valid_repository(repository) or forge not in {"forgejo", "github"}
    ):
        return None
    if repository is None and forge is not None:
        return None
    deployment = site.get("deployment")
    if deployment not in {None, "main", "preview"}:
        return None
    if deployment and not repository:
        return None
    end = site.get("end")
    if end is not None and (
        isinstance(end, bool) or not isinstance(end, (int, float))
    ):
        return None
    active = site.get("active") is True
    port = site.get("port")
    if active and (
        isinstance(port, bool)
        or not isinstance(port, int)
        or not low <= port <= high
    ):
        return None
    return {
        **site,
        "name": name,
        "domain": domain,
        "active": active,
        "image": image,
        "public": site.get("public") is True and deployment != "preview",
        "remove": site.get("remove") is True,
        "viewerRequests": sorted(set(viewers)),
        "revision": int(site.get("revision", 0)),
        "launchRevision": int(site.get("launchRevision", 0)),
    }


def numeric_account(kind, value):
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise Error(f"{kind} returned a non-numeric account ID")
    return f"{kind}-{value}"


def api_json(request):
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return json.loads(response.read())
    except (urllib.error.URLError, json.JSONDecodeError) as error:
        raise Error(f"repository collaborator lookup failed: {error}")


def secret(path):
    value = Path(path).read_text(encoding="utf-8").strip()
    if not value:
        raise Error(f"credential file {path} is empty")
    return value


def github_collaborators(repository, token_file):
    owner, project = repository.split("/", 1)
    collaborators = set()
    page = 1
    while True:
        query = urllib.parse.urlencode({"per_page": 100, "page": page})
        url = (
            "https://api.github.com/repos/"
            + urllib.parse.quote(owner, safe="") + "/"
            + urllib.parse.quote(project, safe="") + "/collaborators?" + query
        )
        request = urllib.request.Request(
            url,
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": "Bearer " + secret(token_file),
                "User-Agent": "site-sync",
                "X-GitHub-Api-Version": "2026-03-10",
            },
        )
        result = api_json(request)
        if not isinstance(result, list):
            raise Error("GitHub returned an invalid collaborator list")
        for entry in result:
            if isinstance(entry, dict):
                collaborators.add(numeric_account("github", entry.get("id")))
        if len(result) < 100:
            return sorted(collaborators)
        page += 1


def forgejo_collaborators(repository, origin, token_file):
    owner, project = repository.split("/", 1)
    collaborators = set()
    page = 1
    while True:
        query = urllib.parse.urlencode({"limit": 100, "page": page})
        url = (
            origin.rstrip("/") + "/api/v1/repos/"
            + urllib.parse.quote(owner, safe="") + "/"
            + urllib.parse.quote(project, safe="") + "/collaborators?" + query
        )
        request = urllib.request.Request(
            url,
            headers={
                "Accept": "application/json",
                "Authorization": "token " + secret(token_file),
            },
        )
        result = api_json(request)
        if not isinstance(result, list):
            raise Error("Forgejo returned an invalid collaborator list")
        for entry in result:
            if isinstance(entry, dict):
                collaborators.add(numeric_account("forgejo", entry.get("id")))
        if len(result) < 100:
            return sorted(collaborators)
        page += 1


def lan_configuration(active, domain):
    blocks = []
    public = [site for site in active.values() if site["public"]]
    for site in sorted(public, key=lambda item: (item["port"], item["name"])):
        name = site["name"]
        blocks.append(f"""server {{
  listen {site['port']};
  server_name {domain};
  access_log /var/log/nginx/access.log agent-sites;

  location / {{
    proxy_pass http://unix:/run/agent-sites/{name}/web.sock:;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $agent_site_lan_connection;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-Host $host;
    proxy_set_header X-Forwarded-Server $hostname;
    proxy_set_header Forwarded "";
    # Nobody signs in here, so nobody may say who they are.
    proxy_set_header X-Site-Account "";
    proxy_set_header X-Site-Account-Name "";
    proxy_set_header X-Site-Account-Number "";
  }}
}}""")
    return "\n\n".join(blocks) + ("\n" if blocks else "")


def sync(argv):
    parser = argparse.ArgumentParser()
    for name in ["access-directory", "lan-file", "map-file", "register", "reserved", "state"]:
        parser.add_argument(f"--{name}", required=True, type=Path)
    for name in [
        "container", "domain", "forgejo-origin", "forgejo-token", "github-token",
        "nginx-group", "nginx-user", "provision",
    ]:
        parser.add_argument(f"--{name}", required=True)
    parser.add_argument("--notice", action="append", default=[])
    parser.add_argument("--port-from", required=True, type=int)
    parser.add_argument("--port-to", required=True, type=int)
    args = parser.parse_args(argv)

    notice_files = {}
    for value in args.notice:
        owner, separator, filename = value.partition("=")
        if not separator or not valid_account(owner) or not filename:
            raise Error("a notice credential must be OWNER=PATH")
        notice_files[owner] = Path(filename)

    state = load(args.state, {})
    state.setdefault("resolutions", {})
    state.setdefault("sites", {})
    state.setdefault("notices", {})
    state.setdefault("uninvited", [])
    state.setdefault("routes", None)
    state.setdefault("lan", None)
    reserved = set(load(args.reserved, []))
    sites = {}
    for name, site in register(args.register).items():
        site = checked(name, site, reserved, args.port_from, args.port_to, args.domain)
        if site:
            sites[name] = site

    def container(*values):
        return run([
            "nixos-container", "run", args.container, "--",
            # The program keeps this service's PATH, which knows nothing of the box.
            "/run/current-system/sw/bin/site-admin",
            *map(str, values),
        ])

    def provision(action, *values):
        return run([args.provision, action, *values], False)

    def resolve(request, owner, site):
        if valid_stable_account(request):
            return request
        if request in state["resolutions"]:
            return state["resolutions"][request]
        if ":" in request:
            kind, name = request.split(":", 1)
        else:
            kind, name = "kanidm", request
        result = provision("resolve", kind, name)
        created = False
        reset = None
        if result.returncode and kind == "kanidm":
            created_result = provision("create-person", name, name)
            if created_result.returncode:
                raise Error(f"cannot create {name}: {created_result.stderr.strip()}")
            # Kept until the invitation is written, so that a failure in between doesn't lose it.
            state["uninvited"].append(name)
            save_json(args.state, state)
        if kind == "kanidm" and name in state["uninvited"]:
            created = True
            reset = provision("reset-link", name)
            result = provision("resolve", kind, name)
        if result.returncode:
            raise Error(f"cannot resolve {request}: {result.stderr.strip()}")
        account = result.stdout.strip()
        if not valid_stable_account(account) or not account.startswith(f"{kind}-"):
            raise Error(f"the resolver returned an invalid identity for {request}")
        if created:
            if reset is None or reset.returncode:
                raise Error(f"cannot create a reset link for {name}")
            link = reset.stdout.strip()
            parsed = urllib.parse.urlsplit(link)
            if parsed.scheme != "https" or parsed.path != "/ui/reset" or not parsed.query:
                raise Error("invalid account reset link")
            key = f"{site}:{request}"
            state["notices"][key] = {
                "owner": owner,
                "account": account,
                "site": site,
                "url": link,
                "transaction": uuid.uuid4().hex,
            }
            state["uninvited"].remove(name)
        state["resolutions"][request] = account
        # Provisioning is persisted before launch so an interrupted pass cannot invite twice.
        save_json(args.state, state)
        return account

    def collaborators(site):
        if not site.get("repository"):
            return []
        previous = state["sites"].get(site["name"], {})
        if (
            previous.get("launchRevision") == site["launchRevision"]
            and isinstance(previous.get("collaborators"), list)
            and all(valid_stable_account(v) for v in previous["collaborators"])
        ):
            return previous["collaborators"]
        if site["forge"] == "github":
            return github_collaborators(site["repository"], args.github_token)
        return forgejo_collaborators(
            site["repository"], args.forgejo_origin, args.forgejo_token
        )

    active = {}
    failures = []
    front = pwd.getpwnam(args.nginx_user).pw_uid
    now = time.time()

    def settle(name, site):
        if site["remove"] or (site.get("end") is not None and site["end"] <= now):
            # Its visitors go first; the rest is tried again on the next pass if it fails.
            result = provision("unregister-site", name)
            container("remove", name)
            if result.returncode:
                raise Error(f"cannot unregister it: {result.stderr.strip()}")
            state["sites"].pop(name, None)
            return
        if not site["active"]:
            container("stop", name)
            return

        previous = state["sites"].get(name)
        if previous:
            # What it had stays open to whoever may still see it, should anything below fail.
            active[name] = {
                **site,
                "ownerAccount": previous["ownerAccount"],
                "viewers": [
                    account
                    for account in (
                        state["resolutions"].get(request, request) for request in site["viewerRequests"]
                    )
                    if valid_stable_account(account)
                ],
                "collaborators": previous["collaborators"],
            }
        viewers = []
        for request in site["viewerRequests"]:
            # A misspelt name keeps out only itself.
            try:
                viewers.append(resolve(request, site["owner"], name))
            except (Error, OSError, ValueError) as error:
                failures.append(f"{name}: {error}")
        accounts = {
            "ownerAccount": resolve(site["owner"], site["owner"], name),
            "viewers": viewers,
            "collaborators": collaborators(site),
        }
        result = provision("register-site", name)
        if result.returncode:
            raise Error(f"cannot register it: {result.stderr.strip()}")
        container("--front", front, "ensure", name)
        launched = previous and previous.get("launchRevision") == site["launchRevision"]
        container("start" if launched else "restart", name)
        active[name] = {**site, **accounts}
        state["sites"][name] = {"launchRevision": site["launchRevision"], **accounts}

    for name, site in sites.items():
        # One site's fault, an unknown viewer for one, must not hold up the others or anybody's removal.
        try:
            settle(name, site)
        except (Error, OSError, ValueError) as error:
            failures.append(f"{name}: {error}")

    for name in list(state["sites"]):
        if name not in sites or sites[name]["remove"]:
            state["sites"].pop(name, None)

    routes = "".join(
        f"{name}.{args.domain} unix:/run/agent-sites/{name}/web.sock:;\n"
        for name, site in sorted(active.items())
    )
    lan = lan_configuration(active, args.domain)
    changed = routes != state["routes"] or lan != state["lan"]
    if routes != state["routes"]:
        atomic(args.map_file, routes.encode(), 0o640, args.nginx_group)
    if lan != state["lan"]:
        atomic(args.lan_file, lan.encode(), 0o640, args.nginx_group)

    for kind in ["public", "viewers"]:
        directory = args.access_directory / kind
        expected = set()
        for name, site in active.items():
            if kind == "public" and site["public"]:
                text = f"{name}.{args.domain} 1;\n"
            elif kind == "viewers" and not site["public"]:
                accounts = {site["ownerAccount"], *site["viewers"], *site["collaborators"]}
                text = "".join(
                    f"{name}.{args.domain}:{account} 1;\n"
                    for account in sorted(accounts)
                )
            else:
                continue
            filename = f"{name}.conf"
            expected.add(filename)
            path = directory / filename
            if not path.exists() or path.read_text() != text:
                atomic(path, text.encode(), 0o640, args.nginx_group)
                changed = True
        for path in directory.glob("*.conf"):
            if path.name not in expected:
                path.unlink()
                changed = True
    if changed:
        run(["systemctl", "reload", "nginx.service"])
    state["routes"] = routes
    state["lan"] = lan

    for key, item in list(state["notices"].items()):
        if item["owner"] not in notice_files:
            raise Error(f"no notice credential for {item['owner']}")
        try:
            notice(
                notice_files[item["owner"]],
                f"{item['account']} was named by {item['site']}.{args.domain}. "
                "Set up its shared sites login within one day: "
                f"{item['url']}",
                item["transaction"],
            )
        except Exception as error:
            print(f"site notice for {item['account']} is pending: {error}", file=sys.stderr)
        else:
            del state["notices"][key]
    save_json(args.state, state)
    if failures:
        raise Error("; ".join(failures))


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in {"box", "admin", "launch", "sync"}:
        raise Error("usage: site-sync.py {box|admin|launch|sync} ...")
    globals()[sys.argv[1]](sys.argv[2:])


if __name__ == "__main__":
    try:
        main()
    except (Error, KeyError, OSError, ValueError, json.JSONDecodeError) as error:
        print(f"site-sync: {error}", file=sys.stderr)
        sys.exit(1)
