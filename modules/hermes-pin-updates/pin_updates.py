"""Runs the weekly pinned-version proposal over each configured repository and posts the reports in Matrix.

Called with the settings file the module writes: the repositories, the paths of the secrets, and Hermes' own settings.
"""

import datetime
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

SETTINGS = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
STATE = Path(os.environ["STATE_DIRECTORY"])
SECRETS = {name: Path(path) for name, path in SETTINGS["secrets"].items()}
RUN_DATE = datetime.datetime.now().strftime("%Y-%m-%d")
PROPOSAL_BRANCH = "hermes/pin-updates-" + RUN_DATE.replace("-", "")
HTTP_TIMEOUT = 15.0
MATRIX_RETRY_SECONDS = 90.0


class MatrixError(Exception):
    def __init__(self, message, retry_after=None):
        super().__init__(message)
        self.retry_after = retry_after


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(
    urllib.request.ProxyHandler({}), NoRedirect()
)


def one_line_secret(path):
    value = path.read_text(encoding="utf-8").rstrip("\r\n")
    if not value or "\n" in value or "\r" in value:
        raise RuntimeError(f"{path} must contain one non-empty line")
    return value


def prepare_directories():
    home = STATE / "home"
    hermes_home = STATE / "hermes"
    for directory in (
        home,
        hermes_home,
        STATE / "cache",
        STATE / "config",
        STATE / "data",
        STATE / "logs",
        STATE / "work",
    ):
        directory.mkdir(parents=True, exist_ok=True)
        directory.chmod(0o700)
    for child in ("cache", "cron", "logs", "memories", "plugins", "sessions"):
        directory = hermes_home / child
        directory.mkdir(exist_ok=True)
        directory.chmod(0o700)
    shutil.copyfile(SETTINGS["hermesConfig"], hermes_home / "config.yaml")
    (hermes_home / "config.yaml").chmod(0o600)
    return home, hermes_home


def agent_environment(home, hermes_home):
    environment = os.environ.copy()
    environment.update(
        {
            "DO_NOT_TRACK": "1",
            "GH_CONFIG_DIR": str(STATE / "config" / "gh"),
            "GIT_TERMINAL_PROMPT": "0",
            "GH_TOKEN": one_line_secret(SECRETS["github"]),
            "HERMES_HOME": str(hermes_home),
            "HOME": str(home),
            "NO_COLOR": "1",
            "UPKEEP_LLM_TOKEN": one_line_secret(SECRETS["model"]),
            "XDG_CACHE_HOME": str(STATE / "cache"),
            "XDG_CONFIG_HOME": str(STATE / "config"),
            "XDG_DATA_HOME": str(STATE / "data"),
        }
    )
    if "forge" in SECRETS:
        environment["UPKEEP_FORGE_TOKEN_FILE"] = str(SECRETS["forge"])
    Path(environment["GH_CONFIG_DIR"]).mkdir(parents=True, exist_ok=True)
    return environment


def checked(arguments, *, cwd=None, env, stdout=None):
    return subprocess.run(
        arguments,
        cwd=cwd,
        env=env,
        check=True,
        stdout=stdout,
        text=stdout is None,
    )


def output(arguments, *, env):
    return subprocess.check_output(arguments, env=env, text=True).strip()


def forge_user(repository):
    api = repository["url"].removesuffix(repository["path"] + ".git") + "api/v1"
    request = urllib.request.Request(
        api + "/user",
        headers={"Authorization": "token " + one_line_secret(SECRETS["forge"])},
    )
    with OPENER.open(request, timeout=HTTP_TIMEOUT) as response:
        return json.load(response)


def configure_git(environment):
    """Both logins for git over HTTPS, and per host the name and address its commits carry."""
    checked(["gh", "auth", "setup-git"], env=environment)
    identities = {}
    for repository in SETTINGS["repositories"]:
        host = repository["host"]
        if host in identities:
            continue
        if host == "github.com":
            user = json.loads(output(["gh", "api", "user"], env=environment))
            identities[host] = (
                user["login"],
                f"{user['id']}+{user['login']}@users.noreply.github.com",
            )
        else:
            user = forge_user(repository)
            identities[host] = (user["login"], user["email"])
            # Git asks this for the login, so the token is in no command line and in no checkout.
            helper = (
                "!f() { echo username=upkeep; "
                f"echo password=$(cat {shlex.quote(str(SECRETS['forge']))}); }}; f"
            )
            checked(
                ["git", "config", "--global", f"credential.{repository['url'].split(repository['path'])[0]}.helper", helper],
                env=environment,
            )
    return identities


def prepare_repository(repository, destination, identities, environment):
    url = repository["url"]
    branch = repository["branch"]
    if destination.exists() and not (destination / ".git").is_dir():
        raise RuntimeError(f"{destination} exists but is not a Git checkout")

    if not destination.exists():
        checked(
            [
                "git",
                "clone",
                "--origin",
                "origin",
                "--branch",
                branch,
                "--",
                url,
                str(destination),
            ],
            env=environment,
        )
    else:
        actual_url = subprocess.check_output(
            ["git", "-C", str(destination), "remote", "get-url", "origin"],
            env=environment,
            text=True,
        ).strip()
        if actual_url.rstrip("/") != url.rstrip("/"):
            raise RuntimeError(
                f"checkout origin {actual_url!r} does not match {url!r}"
            )
        checked(
            ["git", "-C", str(destination), "fetch", "--prune", "origin"],
            env=environment,
        )

    base = f"origin/{branch}"
    for arguments in (
        ["checkout", "-B", "pin-updates-base", base],
        ["reset", "--hard", base],
        ["clean", "-ffdx"],
    ):
        checked(["git", "-C", str(destination), *arguments], env=environment)
    login, email = identities[repository["host"]]
    checked(
        ["git", "-C", str(destination), "config", "user.name", login],
        env=environment,
    )
    checked(
        ["git", "-C", str(destination), "config", "user.email", email],
        env=environment,
    )


def run_proposal(repository, identities, environment):
    name = repository["name"]
    destination = STATE / "work" / name
    prepare_repository(repository, destination, identities, environment)
    run_environment = environment.copy()
    run_environment.update(
        {
            "UPKEEP_BASE_BRANCH": repository["branch"],
            "UPKEEP_PROPOSAL_BRANCH": PROPOSAL_BRANCH,
            "UPKEEP_REPOSITORY_HOST": repository["host"],
            "UPKEEP_REPOSITORY_NAME": name,
            "UPKEEP_REPOSITORY_PATH": repository["path"],
            "UPKEEP_REPOSITORY_URL": repository["url"],
            "UPKEEP_RUN_DATE": RUN_DATE,
        }
    )
    report_path = STATE / "logs" / f"{RUN_DATE}-{name}.md"
    command = [
        "hermes",
        "--in",
        str(destination),
        "chat",
        "--quiet",
        "--yolo",
        "--ignore-rules",
        "--oneshot",
        "--source",
        "tool",
        "--toolsets",
        "terminal,file",
        "--query-file",
        SETTINGS["instructions"],
    ]
    with report_path.open("w", encoding="utf-8") as report:
        completed = subprocess.run(
            command,
            cwd=destination,
            env=run_environment,
            stdout=report,
            check=False,
        )
    text = report_path.read_text(encoding="utf-8").strip()
    status = completed.returncode
    if not text:
        text = "The agent returned no report; inspect the service journal."
        status = status or 1
    if completed.returncode != 0:
        text += (
            f"\n\nThe agent exited with status {completed.returncode}; "
            "do not treat this run as complete."
        )
    return status, text


def matrix_assignments():
    values = {}
    for raw_line in SECRETS["matrix"].read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator or not key:
            raise MatrixError("the Matrix secret is not an assignment file")
        values[key] = value
    token = values.get("MATRIX_TOKEN")
    room = values.get("MATRIX_ROOM")
    if not token or not room:
        raise MatrixError("MATRIX_TOKEN and MATRIX_ROOM are required")
    homeserver = values.get("MATRIX_HOMESERVER", SETTINGS["homeserver"]).rstrip("/")
    return homeserver, token, room


def matrix_request(homeserver, token, method, path, body):
    request = urllib.request.Request(
        homeserver + path,
        data=json.dumps(body).encode("utf-8"),
        headers={
            "Accept": "application/json",
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json",
        },
        method=method,
    )
    try:
        with OPENER.open(request, timeout=HTTP_TIMEOUT) as response:
            payload = response.read()
    except urllib.error.HTTPError as error:
        detail = error.read(2048).decode("utf-8", errors="replace")
        retry_after = None
        header = error.headers.get("Retry-After")
        if header:
            try:
                retry_after = float(header)
            except ValueError:
                pass
        if retry_after is None:
            try:
                retry_after = (
                    float(json.loads(detail)["retry_after_ms"]) / 1000
                )
            except (KeyError, TypeError, ValueError, json.JSONDecodeError):
                pass
        raise MatrixError(
            f"Matrix returned HTTP {error.code}: {detail}",
            retry_after=retry_after,
        ) from error
    except (OSError, urllib.error.URLError) as error:
        raise MatrixError(f"Matrix request failed: {error}") from error
    try:
        result = json.loads(payload) if payload else {}
    except ValueError as error:
        raise MatrixError("Matrix returned invalid JSON") from error
    if not isinstance(result, dict):
        raise MatrixError("Matrix returned an unexpected response")
    return result


def post_matrix(message):
    homeserver, token, room = matrix_assignments()
    join_path = "/_matrix/client/v3/join/" + urllib.parse.quote(room, safe="")
    transaction = f"hermes-pin-updates-{RUN_DATE}"
    deadline = time.monotonic() + MATRIX_RETRY_SECONDS
    delay = 1.0
    last_error = "no attempt was made"
    while True:
        try:
            joined = matrix_request(
                homeserver, token, "POST", join_path, {}
            )
            room_id = joined.get("room_id")
            if not isinstance(room_id, str):
                raise MatrixError("joining the room returned no room ID")
            send_path = (
                "/_matrix/client/v3/rooms/"
                + urllib.parse.quote(room_id, safe="")
                + "/send/m.room.message/"
                + urllib.parse.quote(transaction, safe="")
            )
            sent = matrix_request(
                homeserver,
                token,
                "PUT",
                send_path,
                {"body": message, "msgtype": "m.text"},
            )
            print(f"Matrix event: {sent.get('event_id')}", flush=True)
            return True
        except (KeyError, MatrixError, OSError, ValueError) as error:
            last_error = str(error) or error.__class__.__name__
            retry_after = getattr(error, "retry_after", None)

        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        if retry_after is not None:
            delay = max(delay, retry_after)
        time.sleep(min(delay, remaining))
        delay = min(delay * 2, 8.0)
    print(
        f"Matrix delivery failed; last reply: {last_error}",
        file=sys.stderr,
        flush=True,
    )
    return False


def main():
    home, hermes_home = prepare_directories()
    try:
        environment = agent_environment(home, hermes_home)
        identities = configure_git(environment)
    except (KeyError, OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
        print(f"pin-update setup failed: {error}", file=sys.stderr, flush=True)
        return 1

    failed = False
    sections = []
    for repository in SETTINGS["repositories"]:
        name = repository["name"]
        try:
            status, report = run_proposal(repository, identities, environment)
            if status != 0:
                failed = True
        except (KeyError, OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
            failed = True
            report = f"The run failed before completion: {error}"
        sections.append(f"## {name}\n{report}")

    message = (
        f"Weekly pinned-version proposal {RUN_DATE}\n\n"
        + "\n\n".join(sections)
    )
    try:
        if not post_matrix(message):
            failed = True
    except (KeyError, MatrixError, OSError, ValueError) as error:
        print(f"Matrix delivery failed: {error}", file=sys.stderr, flush=True)
        failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
