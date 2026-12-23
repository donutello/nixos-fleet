import argparse
import fcntl
import http.client
import io
import json
import os
import pwd
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

NAME = re.compile(r"[a-z0-9]+(-[a-z0-9]+)*")
REPOSITORY = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
STATIC_COMMAND = "serve-folder"
# A site serves its whole tree, so a project folder would publish its history and its secrets.
UNPUBLISHED = {".direnv", ".env", ".envrc", ".git", ".venv", "node_modules"}


class Error(Exception):
    pass


def check_name(name):
    if len(name) > 63 or not NAME.fullmatch(name):
        raise Error(
            "a site name is one label of at most 63 lowercase letters, digits or "
            "single hyphens, with hyphens only between letters or digits"
        )


def configuration(path):
    with path.open(encoding="utf-8") as stream:
        value = json.load(stream)
    if not isinstance(value, dict):
        raise Error("the site client configuration must be a JSON object")
    for field in ("host", "key", "knownHosts"):
        if not isinstance(value.get(field), str) or not value[field]:
            raise Error(f"the site client configuration needs a non-empty {field}")
    port = value.get("port")
    if isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535:
        raise Error("the site client configuration needs a valid TCP port")

    # A box pins its client to the person logged in; CI instead derives ownership from its deploy key.
    user = value.get("user")
    if user is not None:
        local_user = pwd.getpwuid(os.getuid()).pw_name
        if local_user != user:
            raise Error(f"site on this box must run as {user}, not {local_user}")
    return value


def ensure_key(path, generate):
    if path.exists():
        mode = path.lstat().st_mode
        if not stat.S_ISREG(mode) or path.is_symlink():
            raise Error(f"{path} is not a regular private-key file")
        return
    if not generate:
        raise Error(
            f"{path} does not exist; a CI configuration must name the repository's deploy-key file"
        )

    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    lock_path = path.parent / "generate.lock"
    with lock_path.open("a+") as lock:
        os.chmod(lock_path, 0o600)
        fcntl.flock(lock, fcntl.LOCK_EX)
        if path.exists():
            return
        with tempfile.TemporaryDirectory(prefix=".key-", dir=path.parent) as temporary:
            generated = Path(temporary) / "id_ed25519"
            subprocess.run(
                [
                    "ssh-keygen",
                    "-q",
                    "-t",
                    "ed25519",
                    "-N",
                    "",
                    "-C",
                    f"{pwd.getpwuid(os.getuid()).pw_name}-devbox-sites",
                    "-f",
                    str(generated),
                ],
                check=True,
            )
            os.chmod(generated, 0o600)
            os.replace(generated, path)
            os.replace(generated.with_suffix(".pub"), path.with_suffix(".pub"))
    os.chmod(path, 0o600)


def ssh_arguments(config, tty=False):
    return [
        "ssh",
        "-p",
        str(config["port"]),
        "-i",
        config["key"],
        "-o",
        "BatchMode=yes",
        "-o",
        "ConnectTimeout=15",
        "-o",
        "GlobalKnownHostsFile=/dev/null",
        "-o",
        "IdentitiesOnly=yes",
        "-o",
        "LogLevel=ERROR",
        "-o",
        "StrictHostKeyChecking=yes",
        "-o",
        f"UserKnownHostsFile={config['knownHosts']}",
        "-t" if tty else "-T",
        f"sites@{config['host']}",
    ]


def ssh_failed(config, status):
    if status == 255:
        if config.get("user") is not None:
            detail = (
                "If this box's key has not been registered, give "
                f"{Path(config['key']).with_suffix('.pub')} to an admin for the "
                "per-person sites key setting; never substitute a fleet key."
            )
        else:
            detail = "Check that the configured key is registered as this repository's deploy key."
        raise Error(
            "SSH could not reach or authenticate to the sites box. " + detail
        )
    raise Error(f"the sites box command failed with status {status}")


def decode_response(output):
    try:
        return json.loads(output)
    except json.JSONDecodeError as error:
        raise Error("the sites box returned an invalid response") from error


def remote(config, arguments):
    result = subprocess.run(
        ssh_arguments(config) + [shlex.join(arguments)],
        text=True,
        capture_output=True,
    )
    if result.stderr:
        print(result.stderr, file=sys.stderr, end="")
    if result.returncode:
        ssh_failed(config, result.returncode)
    return decode_response(result.stdout)


def archive_directory(directory, stream):
    def add(archive, directory_path, relative):
        with os.scandir(directory_path) as entries:
            ordered = sorted(entries, key=lambda entry: entry.name)
        for entry in ordered:
            path = Path(entry.path)
            child = relative / entry.name
            if entry.name in UNPUBLISHED:
                raise Error(f"{path} must not be published; push a folder that holds only the site")
            mode = entry.stat(follow_symlinks=False).st_mode
            if stat.S_ISDIR(mode):
                archive.add(path, arcname=child.as_posix(), recursive=False)
                add(archive, path, child)
            elif stat.S_ISREG(mode):
                archive.add(path, arcname=child.as_posix(), recursive=False)
            else:
                raise Error(f"{path} is not a regular file or directory; push a built tree")

    with tarfile.open(fileobj=stream, mode="w|", format=tarfile.PAX_FORMAT) as archive:
        # Every name of a hard-linked file is sent as a file of its own.
        archive.dereference = True
        add(archive, directory, Path())


def copy_image(image, stream):
    with image.open("rb") as source:
        shutil.copyfileobj(source, stream)


def push_target(options):
    if bool(options.repository) != bool(options.forge):
        raise Error("a repository deployment needs both --repository and --forge")
    if options.repository and not REPOSITORY.fullmatch(options.repository):
        raise Error("a repository must have the form owner/project")
    if options.preview is not None and options.preview < 1:
        raise Error("a preview number must be positive")
    if options.preview is not None and options.public is True:
        raise Error("a preview cannot be public")

    expected = None
    if options.main or options.preview is not None:
        if not options.repository:
            raise Error("main and preview deploys need --repository and --forge")
        expected = options.repository.split("/", 1)[1].lower()
        check_name(expected)
        if options.preview is not None:
            expected = f"{expected}-pr{options.preview}"

    directory = None
    image = None
    if options.image is not None:
        if options.command is not None:
            raise Error("an image push takes no --command")
        if options.name is not None:
            raise Error("an image push takes only one positional argument: its site name")
        name = None if options.directory is None else str(options.directory)
        image = options.image.expanduser().resolve()
        if not image.is_file():
            raise Error(f"{image} is not a container-image archive")
    else:
        if options.directory is None:
            raise Error("a directory push needs a directory, or use --image FILE")
        directory = options.directory.expanduser().resolve()
        if not directory.is_dir():
            raise Error(f"{directory} is not a directory")
        name = options.name
        if name is None and expected is None:
            name = directory.name

    if name is None:
        name = expected
    if name is None:
        raise Error(
            "an image push needs a site name, or --main/--preview with --repository"
        )
    check_name(name)
    if expected is not None and name != expected:
        raise Error(f"this deployment must be named {expected}")
    return directory, image, name


def change_arguments(options):
    arguments = []
    if options.awake:
        arguments.append("--awake")
    if options.keep:
        arguments.append("--keep")
    if options.lifetime:
        arguments.extend(["--for", options.lifetime])
    if options.public is not None:
        arguments.append("--public" if options.public else "--private")
    for viewer in options.viewer or []:
        arguments.extend(["--viewer", viewer])
    return arguments


def deployment_arguments(options):
    arguments = []
    if options.main:
        arguments.append("--main")
    if options.preview is not None:
        arguments.extend(["--preview", str(options.preview)])
    if options.repository:
        arguments.extend(["--repository", options.repository])
    if options.forge:
        arguments.extend(["--forge", options.forge])
    return arguments


def push(config, options):
    directory, image, name = push_target(options)
    arguments = ["push", name]
    if image is not None:
        arguments.append("--image")
    else:
        arguments.extend(
            [
                "--command",
                options.command or STATIC_COMMAND,
                "--source",
                str(options.source or directory),
            ]
        )
    arguments.extend(change_arguments(options))
    arguments.extend(deployment_arguments(options))

    process = subprocess.Popen(
        ssh_arguments(config) + [shlex.join(arguments)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        text=False,
    )
    try:
        if image is not None:
            copy_image(image, process.stdin)
        else:
            archive_directory(directory, process.stdin)
        process.stdin.close()
    except Exception:
        process.kill()
        process.wait()
        raise
    output = process.stdout.read()
    status = process.wait()
    if status:
        ssh_failed(config, status)
    return decode_response(output)


def add_change_options(parser):
    parser.add_argument(
        "--awake",
        action="store_true",
        help="keep the site running instead of stopping it after an idle period",
    )
    ending = parser.add_mutually_exclusive_group()
    ending.add_argument("--for", dest="lifetime", metavar="TIME")
    ending.add_argument("--keep", action="store_true")
    visibility = parser.add_mutually_exclusive_group()
    visibility.add_argument("--public", dest="public", action="store_true")
    visibility.add_argument("--private", dest="public", action="store_false")
    parser.set_defaults(public=None)
    parser.add_argument(
        "--viewer",
        action="append",
        metavar="ACCOUNT",
        help="replace the viewer list; repeat for each account",
    )


class AgentReply(io.BytesIO):
    def makefile(self, *_args, **_kwargs):
        return self


def ask_as_agent(config, options):
    body = b""
    if options.data is not None:
        body = sys.stdin.buffer.read() if options.data == "-" else Path(options.data).read_bytes()
    if not options.path.startswith("/") or re.search(r"\s", options.path):
        raise Error("the path starts with / and holds no spaces")
    method = options.method or ("POST" if options.data is not None else "GET")
    head = [f"{method} {options.path} HTTP/1.1", f"Host: {options.name}", "Connection: close"]
    if options.data is not None:
        head += [f"Content-Type: {options.type}", f"Content-Length: {len(body)}"]
    result = subprocess.run(
        ssh_arguments(config) + [shlex.join(["agent", options.name])],
        input="\r\n".join([*head, "", ""]).encode() + body,
        stdout=subprocess.PIPE,
    )
    if result.returncode:
        ssh_failed(config, result.returncode)
    try:
        response = http.client.HTTPResponse(AgentReply(result.stdout))
        response.begin()
        answer = response.read()
    except (http.client.HTTPException, OSError) as error:
        raise Error("the site's agent channel gave no HTTP answer") from error
    sys.stdout.buffer.write(answer)
    sys.stdout.buffer.flush()
    if response.status >= 400:
        raise Error(f"the site answered {response.status} {response.reason}")
    return 0


def database(config, name):
    result = subprocess.run(
        ssh_arguments(config, tty=True) + [shlex.join(["db", name])]
    )
    return result.returncode


def arguments():
    parser = argparse.ArgumentParser(prog="site")
    parser.add_argument("--config", required=True, type=Path)
    commands = parser.add_subparsers(dest="action", required=True)

    push_parser = commands.add_parser(
        "push", help="publish or replace a site's files or container image"
    )
    push_parser.add_argument(
        "directory",
        nargs="?",
        type=Path,
        help="directory to push, or the site name when --image is used",
    )
    push_parser.add_argument("name", nargs="?", help="name for a directory push")
    push_parser.add_argument(
        "--command",
        help="launch command; the default serves the folder as a static site",
    )
    push_parser.add_argument(
        "--source",
        type=Path,
        metavar="DIRECTORY",
        help="where the site was built from, for `site list`; the default is the pushed folder",
    )
    push_parser.add_argument(
        "--image",
        type=Path,
        metavar="FILE",
        help="push a container-image archive instead of a directory",
    )
    deployment = push_parser.add_mutually_exclusive_group()
    deployment.add_argument(
        "--main",
        action="store_true",
        help="deploy the repository's kept, always-awake main site",
    )
    deployment.add_argument(
        "--preview",
        type=int,
        metavar="NUMBER",
        help="deploy the site for pull request NUMBER",
    )
    push_parser.add_argument("--repository", metavar="OWNER/PROJECT")
    push_parser.add_argument("--forge", choices=("forgejo", "github"))
    add_change_options(push_parser)

    commands.add_parser("list", help="read the live sites register")

    for action, help_text in [
        ("check", "open a site's first page and show its answer and its log"),
        ("db", "inspect a running site's database"),
        ("give", "stop a site but retain its files and data"),
        ("rm", "delete a site and all its files and data"),
    ]:
        command = commands.add_parser(action, help=help_text)
        command.add_argument("name")

    agent_parser = commands.add_parser(
        "agent", help="send one HTTP request to a site's agent-only channel, waking the site"
    )
    agent_parser.add_argument("name")
    agent_parser.add_argument("path", help="the route, such as /api/agent/notes")
    agent_parser.add_argument("--data", metavar="FILE", help="request body from a file, or - for stdin")
    agent_parser.add_argument("--type", default="application/json", help="the body's content type")
    agent_parser.add_argument("--method", help="default: GET, or POST with --data")

    set_parser = commands.add_parser(
        "set", help="change sleeping, visibility, viewers or lifetime without pushing"
    )
    set_parser.add_argument("name")
    add_change_options(set_parser)
    return parser.parse_args()


def main():
    options = arguments()
    config = configuration(options.config)
    ensure_key(Path(config["key"]), generate=config.get("user") is not None)

    if options.action == "db":
        check_name(options.name)
        return database(config, options.name)
    if options.action == "agent":
        check_name(options.name)
        return ask_as_agent(config, options)
    if options.action == "push":
        answer = push(config, options)
    elif options.action == "list":
        answer = remote(config, ["list"])
    elif options.action == "check":
        check_name(options.name)
        answer = remote(config, ["check", options.name])
        print("\n".join(answer["log"]))
        if answer["status"] is None or answer["status"] >= 500:
            raise Error(f"the site doesn't work: it answered {answer['status'] or 'nothing'}")
        print(f"the first page answered {answer['status']}")
        return 0
    elif options.action in {"give", "rm"}:
        check_name(options.name)
        answer = remote(config, [options.action, options.name])
    else:
        check_name(options.name)
        changed = (
            options.awake
            or options.keep
            or options.lifetime is not None
            or options.public is not None
            or options.viewer is not None
        )
        if not changed:
            raise Error(
                "site set needs --awake, --for, --keep, --public, --private or --viewer"
            )
        answer = remote(config, ["set", options.name, *change_arguments(options)])
    print(json.dumps(answer, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (Error, OSError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        print(f"site: {error}", file=sys.stderr)
        sys.exit(1)
