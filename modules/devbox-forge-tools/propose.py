"""Works on a person's repositories for the agents in their box: reads, fetches, pushes a branch, opens a pull request, comments.

One request per connection, on standard input and output: a line of JSON, for a push followed by a git bundle. The tokens
stay with this service. It never writes to the default branch of a protected repository and never merges: that takes an approval.
"""

import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

BRANCH = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]*")
REPOSITORY = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
# Webhooks, keys and CI settings can hold secrets, and an agent has no use for them.
READABLE = re.compile(r"/(repos/(?!(search|issues)(/|$))[\w.-]+/[\w.-]+(?!.*/(hooks|keys|secrets|variables)(/|$))(/.*)?|user/repos|repos/search|repos/issues/search|search/\w+)")
KEPT = {"main", "master"}
LIMIT = 4_000_000


class Refused(Exception):
    pass


class WithoutToken(urllib.request.HTTPRedirectHandler):
    """Follows a redirect, as a CI log's, without taking the token along."""

    def redirect_request(self, request, fp, code, msg, headers, newurl):
        new = super().redirect_request(request, fp, code, msg, headers, newurl)
        if new is not None:
            new.remove_header("Authorization")
        return new


OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), WithoutToken())


class Provider:
    def __init__(self, name, settings, token):
        self.name, self.api, self.git, self.token = name, settings["api"], settings["git"], token
        self.protected = {repository.lower() for repository in settings["protected"]}

    def call(self, method, path, body=None):
        request = urllib.request.Request(
            self.api + path,
            data=None if body is None else json.dumps(body).encode(),
            headers={
                "Accept": "application/json",
                "Authorization": f"token {self.token}",
                "Content-Type": "application/json",
                "User-Agent": "propose-changes",
            },
            method=method,
        )
        try:
            with OPENER.open(request, timeout=60) as response:
                return response.read(LIMIT).decode(errors="replace")
        except urllib.error.HTTPError as error:
            detail = error.read(2000).decode(errors="replace")
            raise Refused(f"{self.name} answered HTTP {error.code}: {detail}") from error
        except OSError as error:
            raise Refused(f"{self.name} can't be reached: {error}") from error

    def ask(self, method, path, body=None):
        return json.loads(self.call(method, path, body))

    def own(self, repository):
        """The repository's record, if it is the person's own; in others' they speak for themselves."""
        if REPOSITORY.fullmatch(repository) is None or ".." in repository:
            raise Refused("name the repository as OWNER/NAME")
        login = self.ask("GET", "/user")["login"]
        record = self.ask("GET", f"/repos/{repository}")
        if record["owner"]["login"].lower() != login.lower():
            raise Refused(f"{repository} isn't {login}'s own repository")
        return record, login


def number(request):
    value = request["number"]
    if type(value) is not int or value < 1:
        raise Refused("the number of an issue or pull request is a positive whole number")
    return value


def link(record):
    return {"number": record["number"], "link": record["html_url"]}


def read(provider, request, _):
    path = request["path"]
    plain = urllib.parse.unquote(path.split("?", 1)[0])
    if READABLE.fullmatch(plain) is None or ".." in plain or "%" in plain or re.search(r"[\s\x00-\x1f]", path):
        raise Refused("this path isn't one that agents may read")
    return {"text": provider.call("GET", path)}


def branch_name(request):
    branch = request["branch"]
    if BRANCH.fullmatch(branch) is None or ".." in branch or "//" in branch or branch.endswith(("/", ".", ".lock")):
        raise Refused("that isn't a usable branch name")
    return branch


def git_in(folder, provider):
    """Git without anybody's configuration, that signs in as the person and never prints the token."""
    environment = {
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_TERMINAL_PROMPT": "0",
        "HOME": folder,
        "PATH": os.environ["PATH"],
        "PROPOSE_TOKEN": provider.token,
    }
    helper = '!f() { echo "username=token"; echo "password=$PROPOSE_TOKEN"; }; f'
    clone = str(Path(folder, "clone"))

    def git(*arguments):
        command = ["git", "-C", clone, "-c", f"credential.helper={helper}", "-c", "transfer.fsckObjects=true", *arguments]
        done = subprocess.run(command, env=environment, capture_output=True, text=True, errors="replace")
        printed = (done.stdout + done.stderr).replace(provider.token, "…")
        if done.returncode:
            raise Refused(printed[-3000:])
        return printed

    Path(clone).mkdir()
    git("init", "--quiet", "--bare")
    return git


def fetch(provider, request, _):
    """The branch as a bundle, which follows the answer's line."""
    branch = branch_name(request)
    if REPOSITORY.fullmatch(request["repository"]) is None or ".." in request["repository"]:
        raise Refused("name the repository as OWNER/NAME")
    with tempfile.TemporaryDirectory() as folder:
        git = git_in(folder, provider)
        git("fetch", "--quiet", f"{provider.git}/{request['repository']}.git", f"refs/heads/{branch}:refs/heads/fetched")
        packed = Path(folder, "bundle")
        git("bundle", "create", "--quiet", str(packed), "refs/heads/fetched")
        return {"bundle": packed.read_bytes()}


def push(provider, request, bundle):
    with tempfile.TemporaryDirectory() as folder:
        packed = Path(folder, "bundle")
        with packed.open("wb") as file:
            while chunk := bundle.read(1 << 20):
                file.write(chunk)
        # Only now may it be refused: an answer given while the box is still sending reaches it as a broken pipe.
        record, _login = provider.own(request["repository"])
        branch = branch_name(request)
        # A protected repository's default branch is what something runs, so it moves only by a merge. Forges ignore case.
        if record["full_name"].lower() in provider.protected and branch.lower() in KEPT | {record["default_branch"].lower()}:
            raise Refused(f"nobody pushes to {branch} of {record['full_name']}: push another branch and open a pull request")
        git = git_in(folder, provider)
        git("fetch", "--quiet", str(packed), "refs/heads/proposal:refs/heads/proposal")
        target = f"{provider.git}/{request['repository']}.git"
        return {"text": git("push", target, f"refs/heads/proposal:refs/heads/{branch}")}


def create_repository(provider, request, _):
    """A new repository of the person's own. Always private: making it public is theirs to do."""
    name = request["name"]
    if REPOSITORY.fullmatch(f"owner/{name}") is None or name.startswith((".", "-")):
        raise Refused("that isn't a usable repository name")
    return {"link": provider.ask("POST", "/user/repos", {"name": name, "private": True})["html_url"]}


def propose(provider, request, _):
    record, _login = provider.own(request["repository"])
    body = {"title": request["title"], "body": request["body"], "head": request["branch"], "base": request.get("base") or record["default_branch"]}
    return link(provider.ask("POST", f"/repos/{request['repository']}/pulls", body))


def comment(provider, request, _):
    provider.own(request["repository"])
    path = f"/repos/{request['repository']}/issues/{number(request)}/comments"
    return {"link": provider.ask("POST", path, {"body": request["body"]})["html_url"]}


def open_issue(provider, request, _):
    provider.own(request["repository"])
    return link(provider.ask("POST", f"/repos/{request['repository']}/issues", {"title": request["title"], "body": request["body"]}))


def edit(provider, request, _):
    provider.own(request["repository"])
    changes = {key: request[key] for key in ("title", "body", "state") if request.get(key) is not None}
    if changes.get("state", "open") not in ("open", "closed") or not changes:
        raise Refused("give a title, a body or a state, which is open or closed")
    return link(provider.ask("PATCH", f"/repos/{request['repository']}/issues/{number(request)}", changes))


ACTIONS = {"comment": comment, "create_repository": create_repository, "edit": edit, "fetch": fetch, "open_issue": open_issue, "propose": propose, "push": push, "read": read}


def answer(settings, tokens, line, rest):
    try:
        request = json.loads(line)
        name = request["provider"]
        if name not in settings or request["action"] not in ACTIONS:
            raise Refused("unknown provider or action")
        token = Path(tokens, name).read_text().strip()
        if not token:
            raise Refused(f"the token for {name} is empty")
        return ACTIONS[request["action"]](Provider(name, settings[name], token), request, rest)
    except Refused as error:
        return {"error": str(error)}
    except (AttributeError, KeyError, TypeError, ValueError) as error:
        return {"error": f"the request isn't complete: {type(error).__name__} {error}"}


if __name__ == "__main__":
    known = json.loads(Path(sys.argv[1]).read_text())
    result = answer(known, os.environ["CREDENTIALS_DIRECTORY"], sys.stdin.buffer.readline(1_000_000), sys.stdin.buffer)
    fetched = result.pop("bundle", b"")
    sys.stdout.buffer.write(json.dumps(result | {"done": "error" not in result}).encode() + b"\n" + fetched)
