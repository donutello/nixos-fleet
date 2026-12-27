"""python3 -m pytest test_propose.py (needs pytest and git)"""

import io
import json
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import propose
import pytest

CALLS = []


class Forge(BaseHTTPRequestHandler):
    def reply(self):
        size = int(self.headers.get("Content-Length") or 0)
        CALLS.append((self.command, self.path, json.loads(self.rfile.read(size) or b"null"), self.headers["Authorization"]))
        if self.path == "/away":
            self.send_response(302)
            self.send_header("Location", "/repos/person/thing/log")
            self.end_headers()
            return
        owner = self.path.split("/")[2] if self.path.startswith("/repos/") else ""
        record = {"login": "person", "owner": {"login": owner}, "default_branch": "release-1", "full_name": "/".join(self.path.split("/")[2:4]), "number": 7, "html_url": "https://forge/7"}
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps(record).encode())

    do_GET = do_PATCH = do_POST = reply

    def log_message(self, *_):
        pass


def git(folder, *arguments):
    done = subprocess.run(["git", "-C", folder, "-c", "user.name=a", "-c", "user.email=a@example.org", *arguments], check=True, capture_output=True, text=True)
    return done.stdout.strip()


@pytest.fixture
def ask(tmp_path):
    CALLS.clear()
    server = HTTPServer(("127.0.0.1", 0), Forge)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    tokens = tmp_path / "tokens"
    tokens.mkdir()
    (tokens / "forgejo").write_text("very-secret\n")
    (tmp_path / "forge/person").mkdir(parents=True)
    git(tmp_path, "init", "-q", "--bare", "forge/person/thing.git")
    settings = {"forgejo": {"api": f"http://127.0.0.1:{server.server_port}", "git": str(tmp_path / "forge"), "protected": ["Person/Thing"]}}

    def run(action, bundle=b"", **values):
        line = json.dumps({"action": action, "provider": "forgejo", "repository": "person/thing", **values})
        return propose.answer(settings, tokens, line, io.BytesIO(bundle))

    run.answer = lambda line, rest: propose.answer(settings, tokens, line, rest)
    yield run
    server.shutdown()


@pytest.fixture
def bundle(tmp_path):
    work = tmp_path / "work"
    git(tmp_path, "init", "-q", "-b", "proposal", "work")

    def make(text):
        (work / "file").write_text(text)
        git(work, "add", "file")
        git(work, "commit", "-q", "-m", text)
        git(work, "bundle", "create", "-q", "../b", "refs/heads/proposal")
        return (tmp_path / "b").read_bytes(), git(work, "rev-parse", "HEAD")

    make.work = work
    return make


def test_a_branch_is_pushed_and_moves_only_forward(ask, bundle, tmp_path):
    first, _ = bundle("one")
    assert "error" not in ask("push", first, branch="fix/a")
    second, commit = bundle("two")
    assert "error" not in ask("push", second, branch="fix/a")
    assert git(tmp_path / "forge/person/thing.git", "rev-parse", "fix/a") == commit
    assert "error" in ask("push", first, branch="fix/a")


def test_the_default_branch_of_an_unprotected_repository_moves_only_forward(ask, bundle, tmp_path):
    git(tmp_path, "init", "-q", "--bare", "forge/person/own.git")
    first, _ = bundle("one")
    second, commit = bundle("two")
    for packed in (first, second):
        assert "error" not in ask("push", packed, repository="person/own", branch="main")
    assert git(tmp_path / "forge/person/own.git", "rev-parse", "main") == commit
    assert "error" in ask("push", first, repository="person/own", branch="main")


def test_a_refused_push_is_read_to_its_end_first(ask):
    sent = io.BytesIO(b"x" * 3_000_000)
    line = json.dumps({"action": "push", "provider": "forgejo", "repository": "person/thing", "branch": "main"})
    assert "nobody pushes" in ask.answer(line, sent)["error"]
    assert sent.read() == b""


def test_a_new_repository_is_private(ask):
    assert "error" not in ask("create_repository", name="thing", private=False)
    assert CALLS[-1][:3] == ("POST", "/user/repos", {"name": "thing", "private": True})
    assert "error" in ask("create_repository", name="a/b")


def test_a_branch_is_fetched(ask, bundle, tmp_path):
    packed, commit = bundle("one")
    ask("push", packed, branch="a")
    (tmp_path / "back").write_bytes(ask("fetch", branch="a")["bundle"])
    assert git(tmp_path, "bundle", "list-heads", "back") == f"{commit} refs/heads/fetched"
    assert "error" in ask("fetch", branch="a:refs/heads/b")
    assert "error" in ask("fetch", branch="a", repository="../thing")


@pytest.mark.parametrize("branch", ["main", "master", "MAIN", "release-1", "a..b", "-x", "refs/heads/../main", "a/", "x.lock", "", "a:main", "a b"])
def test_these_branches_are_refused(ask, bundle, branch, tmp_path):
    packed, _ = bundle("one")
    ask("push", packed, branch="kept")
    before = git(tmp_path / "forge/person/thing.git", "for-each-ref")
    assert "error" in ask("push", packed, branch=branch)
    assert git(tmp_path / "forge/person/thing.git", "for-each-ref") == before


@pytest.mark.parametrize("action", ["push", "propose", "comment", "open_issue", "edit"])
def test_nothing_is_written_to_other_peoples_repositories(ask, action):
    answer = ask(action, repository="stranger/thing", branch="a", title="t", body="b", number=1)
    assert "own repository" in answer["error"]
    assert {call[0] for call in CALLS} == {"GET"}


@pytest.mark.parametrize("action", ["merge", "delete", "settings", "", None])
def test_nothing_else_can_be_asked_for(ask, action):
    assert "unknown" in ask(action)["error"]
    assert CALLS == []


@pytest.mark.parametrize("values", [{"state": "merged"}, {}, {"base": "main"}])
def test_an_edit_changes_only_text_and_state(ask, values):
    assert "error" in ask("edit", number=7, **values)
    assert all(call[0] == "GET" for call in CALLS)


@pytest.mark.parametrize("number", ["7/merge", 0, -1, True, "7"])
def test_a_number_is_a_number(ask, number):
    assert "error" in ask("comment", number=number, body="b")
    assert all(call[0] == "GET" for call in CALLS)


def test_a_pull_request_goes_to_the_default_branch(ask):
    assert ask("propose", branch="a", title="t", body="b", base=None) == {"number": 7, "link": "https://forge/7"}
    assert CALLS[-1][:3] == ("POST", "/repos/person/thing/pulls", {"title": "t", "body": "b", "head": "a", "base": "release-1"})


@pytest.mark.parametrize("path", ["/repos/a/b/pulls/4", "/repos/a/b/pulls/4.diff", "/repos/a/b/contents/x?ref=main", "/user/repos", "/repos/search?q=a", "/repos/a/b"])
def test_these_paths_are_read(ask, path):
    assert "text" in ask("read", path=path)


@pytest.mark.parametrize("path", [
    "/user", "/user/keys", "/admin/users", "/repos/a/b/hooks", "/repos/a/b/hooks/1", "/repos/a/b/keys", "/repos/a/b/actions/secrets", "/repos/a/b/actions/variables/X",
    "/repos/a/b/../../../user", "/repos/a/b/%2e%2e/%2e%2e/user", "/repos/a/b/%68ooks", "/repos/a/b/%2568ooks", "repos/a/b", "https://elsewhere/repos/a/b", "/repos/a/b x", "/repos/a/b\nHost: x",
])
def test_these_paths_are_not(ask, path):
    assert "may read" in ask("read", path=path)["error"]
    assert CALLS == []


def test_a_redirect_goes_without_the_token(ask):
    ask("read", path="/repos/a/b")
    assert CALLS[-1][3] == "token very-secret"
    request = propose.urllib.request.Request("http://127.0.0.1/away", headers={"Authorization": "token very-secret"})
    moved = propose.WithoutToken().redirect_request(request, None, 302, "", {}, "http://elsewhere/log")
    assert not moved.has_header("Authorization")


def test_the_token_is_in_no_answer(ask, bundle):
    for answer in (ask("push", bundle("one")[0], branch="a"), ask("push", b"not a bundle", branch="b"), ask("read", path="/repos/a/b")):
        assert "very-secret" not in json.dumps(answer)
