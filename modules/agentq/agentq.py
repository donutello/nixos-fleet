#!/usr/bin/env python3
"""Run workspace tickets as resumable, jailed agent sessions under boxq."""

import argparse
import difflib
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import uuid

import questions
import tickets


ATTEMPTS = 4
BROKEN_REPLIES = 6
# The line a session ends with when its ticket's Touches are too narrow; models like to bold it.
NEEDS_FILES = re.compile(r"^[*` ]*NEEDS-FILES:[*` ]*(.+?)[*` ]*$", re.MULTILINE)


class RunError(Exception):
    pass


class Withdrawn(Exception):
    pass


class ReplanRequired(RunError):
    pass


def read_json(path, default=None):
    return tickets.load_json(path, default)


def write_json(path, value):
    tickets.save_json(path, value)


# The tool servers a handed-off session takes from its project: the web, and none that reaches a server or the forge.
WEB_TOOLS = ("drive-browser", "search-web")


def web_tools(project):
    """The project's selected web tool servers, for a session that starts outside it."""
    servers = read_json(project / "opencode.json", {}).get("mcp", {}).get("servers", {})
    return {
        name: servers[name]
        for name in WEB_TOOLS
        if name in servers and not servers[name].get("disabled")
    }


def load_boxq(path):
    specification = importlib.util.spec_from_file_location("agentq_boxq", path)
    if specification is None or specification.loader is None:
        raise RunError(f"cannot load the boxq client from {path}")
    module = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(module)
    return module


def output_tail(path, limit=16000):
    try:
        text = Path(path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
    return text[-limit:]


def toml_string(value):
    return json.dumps(str(value), ensure_ascii=False)


def is_workspace(path):
    return (path / ".agents" / "workspace.md").is_file() or (
        (path / ".envrc").is_file() and (path / "nix" / "flake.nix").is_file()
    )


def discover_workspaces(root):
    result = []
    skipped = {".git", ".direnv", ".venv", "agentq", "worktrees"}

    def walk(path):
        if is_workspace(path):
            result.append(path)
        try:
            children = sorted(path.iterdir())
        except OSError:
            return
        for child in children:
            if (
                not child.is_dir()
                or child.name in skipped
                or child.name.startswith(".")
                or (child / ".git").exists()
            ):
                continue
            walk(child)

    walk(root)
    return sorted(set(result))


class Runner:
    def __init__(self, configuration, workspace):
        self.configuration = configuration
        self.project = Path(workspace).resolve()
        self.store = tickets.Workspace(self.project)
        self.runs = self.store.state / "runs"
        self.runs.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.git = configuration["git"]
        self.bash = configuration["bash"]

    def run_git(self, repository, *arguments, check=True):
        result = subprocess.run(
            [self.git, "-C", str(repository), *arguments],
            capture_output=True,
            check=False,
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
            text=True,
        )
        if check and result.returncode != 0:
            raise RunError(
                f"git {' '.join(arguments)} failed in {repository}: "
                f"{(result.stderr or result.stdout).strip()}"
            )
        return result

    def repositories(self):
        return {
            child.name: child
            for child in sorted(self.project.iterdir())
            if child.is_dir() and (child / ".git").exists()
        }

    def current_branch(self, repository):
        result = self.run_git(
            repository, "symbolic-ref", "--quiet", "--short", "HEAD"
        )
        branch = result.stdout.strip()
        if not branch:
            raise RunError(f"{repository} is detached; declare its target branch")
        return branch

    def ensure_targets(self, ticket):
        targets = dict(ticket.targets)
        configured = self.store.configuration.get("targets", {})
        repositories = self.repositories()
        for name in ticket.repositories():
            if name not in repositories:
                raise RunError(f"{ticket.id} names unknown repository {name}")
            if name not in targets:
                targets[name] = configured.get(name) or self.current_branch(
                    repositories[name]
                )
            self.run_git(repositories[name], "rev-parse", "--verify", targets[name])
        if targets != ticket.targets:
            self.store.update(
                ticket.id, lambda current: current.data.update({"targets": targets})
            )
            ticket = self.store.get(ticket.id)
        return ticket

    def target_content(self, repository, path, target):
        source = self.repositories()[repository]
        result = self.run_git(source, "show", f"{target}:{path}", check=False)
        if result.returncode != 0:
            existence = self.run_git(
                source, "cat-file", "-e", f"{target}:{path}", check=False
            )
            if existence.returncode != 0:
                return None
            raise RunError(f"cannot read {repository}:{path} at {target}")
        return result.stdout.encode("utf-8")

    def current_fingerprints(self, ticket):
        return (
            tickets.spec_fingerprints(self.project, ticket.spec),
            tickets.touch_fingerprints(
                ticket.touches, ticket.targets, self.target_content
            ),
        )

    def drift(self, ticket):
        spec, touches = self.current_fingerprints(ticket)
        if "spec-hashes" not in ticket.data or "touch-hashes" not in ticket.data:
            raise ReplanRequired("the ticket has no planning fingerprints")
        return (
            tickets.changed_keys(ticket.data["spec-hashes"], spec),
            tickets.changed_keys(ticket.data["touch-hashes"], touches),
        )

    def branch(self, ticket):
        return f"agentq/{ticket.id}"

    def work_root(self, ticket):
        return self.project / "worktrees" / ticket.id

    def work_repositories(self, ticket):
        return ticket.repositories() or sorted(self.repositories())

    def prepare(self, ticket):
        root = self.work_root(ticket)
        root.mkdir(parents=True, exist_ok=True, mode=0o700)
        for name in self.work_repositories(ticket):
            source = self.repositories().get(name)
            if source is None:
                raise RunError(f"{ticket.id} names unknown repository {name}")
            self.run_git(source, "config", "worktree.useRelativePaths", "true")
            checkout = root / name
            if (checkout / ".git").exists():
                continue
            if checkout.exists():
                raise RunError(f"{checkout} exists but is not a Git worktree")
            branch = self.branch(ticket)
            exists = (
                self.run_git(
                    source,
                    "show-ref",
                    "--verify",
                    "--quiet",
                    f"refs/heads/{branch}",
                    check=False,
                ).returncode
                == 0
            )
            arguments = ["worktree", "add"]
            if not exists:
                arguments.extend(["-b", branch])
            arguments.extend(
                [str(checkout), branch if exists else ticket.targets[name]]
            )
            self.run_git(source, *arguments)

        private = root / ".agentq"
        private.mkdir(exist_ok=True, mode=0o700)
        shutil.copyfile(ticket.path, private / "ticket.md")
        for index, part in enumerate(ticket.spec):
            destination = private / "spec" / f"{index:03d}.md"
            destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            tickets.atomic_write(destination, tickets.spec_text(self.project, part))
        write_json(
            private / "paths.json",
            {
                "repositories": {
                    name: str(root / name) for name in self.work_repositories(ticket)
                },
                "spec": ticket.spec,
                "touches": ticket.touches,
            },
        )
        return root

    def rebase(self, ticket):
        root = self.work_root(ticket)
        for name in self.work_repositories(ticket):
            checkout = root / name
            # A Check may leave files of its own changed; they are no part of the work.
            result = self.run_git(
                checkout, "rebase", "--autostash", ticket.targets[name], check=False
            )
            if result.returncode != 0:
                self.run_git(checkout, "rebase", "--abort", check=False)
                raise RunError(
                    f"bringing {ticket.id} up to date in {name} failed: "
                    f"{(result.stderr or result.stdout).strip()}"
                )

    def commit(self, ticket):
        """Puts what the session left on the ticket's branch: the jail keeps the session itself from committing."""
        for name in self.work_repositories(ticket):
            checkout = self.work_root(ticket) / name
            self.run_git(checkout, "add", "--all")
            if self.run_git(checkout, "diff", "--cached", "--quiet", check=False).returncode:
                self.run_git(checkout, "commit", "--no-verify", "-m", ticket.title, "-m", f"Ticket: {ticket.id}")

    def strays(self, ticket):
        """Changed files outside the ticket's Touches, which other tickets may be changing at the same time."""
        result = []
        touches = [tickets.split_touch(touch) for touch in ticket.touches]
        for name in self.work_repositories(ticket):
            allowed = [path.rstrip("/") for repository, path in touches if repository == name]
            changed = self.run_git(
                self.work_root(ticket) / name, "diff", "--name-only", "-z", f"{ticket.targets[name]}...{self.branch(ticket)}"
            ).stdout.split("\0")
            result.extend(
                f"{name}:{path}"
                for path in changed
                if path and not any(path == entry or path.startswith(entry + "/") for entry in allowed)
            )
        return result

    def spec_diff(self, ticket, changed):
        snapshots = self.work_root(ticket) / ".agentq" / "spec"
        chunks = []
        for index, part in enumerate(ticket.spec):
            if part not in changed:
                continue
            try:
                current = tickets.spec_text(self.project, part)
            except tickets.TicketError as error:
                chunks.append(str(error))
                continue
            snapshot = snapshots / f"{index:03d}.md"
            old = snapshot.read_text(encoding="utf-8") if snapshot.exists() else ""
            chunks.extend(
                difflib.unified_diff(
                    old.splitlines(),
                    current.splitlines(),
                    fromfile=f"planned:{part}",
                    tofile=f"current:{part}",
                    lineterm="",
                )
            )
        return "\n".join(chunks)

    def request_replan(self, ticket, reason, changed_spec=()):
        detail = reason
        if changed_spec:
            diff = self.spec_diff(ticket, changed_spec)
            detail = f"{reason}\n{diff}" if diff else reason
        run = self.run_directory(ticket)
        tickets.atomic_write(
            run / "check.log", "the spec changed, plan again\n" + detail
        )
        raise ReplanRequired(detail)

    def prompt(self, ticket, retry=False):
        paths = self.work_root(ticket) / ".agentq"
        failure = output_tail(self.runs / ticket.id / "check.log")
        text = f"""Work on ticket {ticket.id}. Your writable working folder is the ticket worktree.

Goal:
{ticket.goal}

The original ticket is at {paths / 'ticket.md'}. Served spec snapshots are below {paths / 'spec'}.
Repository checkouts and the authoritative path map are in {paths / 'paths.json'}.
Edit only the ticket's declared Touches. Do not edit ticket state, other tickets or run metadata.
If a proper fix needs a file outside the Touches, do not work around it: stop, and end your answer with a line
`NEEDS-FILES: <repository:path, ...> because <why>`. That is a good answer; a workaround is not.
Finish the smallest complete change and leave it in the worktree: the runner commits it and runs the Check.
End with a few sentences on what you did and why, and what you tried that didn't work; they go into the ticket's notes.

Touches:
{json.dumps(ticket.touches, indent=2)}

Check:
{ticket.check}
"""
        if retry and failure:
            text += (
                "\nThe previous attempt failed its Check. Correct the work rather than "
                "describing a hypothetical fix. Failure evidence:\n" + failure
                + "\n\nThe ticket's notes so far:\n" + ticket.notes
            )
        elif self.replies(ticket):
            text += (
                "\nThe previous session was interrupted. Inspect the actual files and "
                "continue from them; do not assume its last command completed."
            )
        return text

    def replies(self, ticket):
        return sorted((self.runs / ticket.id).glob("reply-*.log"))

    def run_directory(self, ticket):
        path = self.runs / ticket.id
        path.mkdir(parents=True, exist_ok=True, mode=0o700)
        return path

    def selected_agent(self, ticket):
        configured = self.store.configuration.get("roleAgents", {})
        return ticket.data.get("agent") or configured.get(ticket.role) or "opencode"

    def launcher(self, agent):
        policy = read_json(self.configuration["policy"])
        driver = {
            "claude": "claudeAgent",
            "codex": "codex",
            "opencode": "opencode",
        }.get(agent)
        if driver is None:
            raise RunError(f"unknown ticket agent {agent}")
        instance = policy["limits"]["providers"]["instances"][driver]
        if not instance.get("locked"):
            raise RunError(f"the {agent} launcher is not locked")
        return instance["binaryPath"]

    def launch(self, ticket, grant, retry=False):
        agent = self.selected_agent(ticket)
        session = ticket.data.get("session", {})
        session_id = session.get("id") if session.get("agent") == agent else None
        replies = self.replies(ticket)
        if session_id is None and replies:
            # The runner stopped before it could note the session.
            session_id = self.parse_reply(agent, replies[-1], 1)["session_id"]
        log = self.run_directory(ticket) / f"reply-{time.time_ns()}.log"
        result = self.session(
            agent, grant, self.work_root(ticket), self.prompt(ticket, retry=retry), log, session_id
        )
        if result.get("session_id"):
            self.store.update(
                ticket.id,
                lambda current: current.data.update(
                    {"session": {"agent": agent, "id": result["session_id"]}}
                ),
            )
        return result

    def session(self, agent, grant, work, prompt, log, session_id=None, withdrawn=lambda: False):
        token = ""
        if grant.get("token_path"):
            try:
                token = Path(grant["token_path"]).read_text(encoding="utf-8").strip()
            except OSError as error:
                raise RunError(f"cannot read the granted endpoint credential: {error}") from error
            if not token or "\n" in token or "\r" in token:
                raise RunError("the granted endpoint credential must be one nonempty line")

        environment = dict(os.environ)
        environment["GIT_TERMINAL_PROMPT"] = "0"
        # A handed-off session hands nothing on.
        environment["AGENTQ_TICKET"] = log.parent.name
        model = grant["model"]
        if agent == "claude":
            command = [
                self.launcher(agent),
                "--print",
                "--output-format",
                "json",
                "--model",
                model,
            ]
            if session_id:
                command.extend(["--resume", session_id])
            environment["ANTHROPIC_BASE_URL"] = grant["api_base"]
            if token:
                environment["ANTHROPIC_AUTH_TOKEN"] = token
        elif agent == "codex":
            command = [
                self.launcher(agent),
                "exec",
                "--json",
                "--skip-git-repo-check",
                "-C",
                str(work),
                "-m",
                model,
                "-c",
                'model_provider="agentq"',
                "-c",
                'model_providers.agentq.name="agentq"',
                "-c",
                f"model_providers.agentq.base_url={toml_string(grant['api_base'])}",
                "-c",
                'model_providers.agentq.env_key="AGENTQ_API_KEY"',
                "-c",
                'model_providers.agentq.wire_api="responses"',
            ]
            if session_id:
                command.extend(["resume", session_id])
            environment["AGENTQ_API_KEY"] = token
        else:
            settings = {
                "providers": {
                    "agentq": {
                        "env": ["AGENTQ_API_KEY"],
                        "models": {model: {"name": model}},
                        "package": "@opencode/ai/providers/openai-compatible",
                        "settings": {"baseURL": grant["api_base"]},
                    }
                }
            }
            if servers := web_tools(self.project):
                settings["mcp"] = {"servers": servers}
            write_json(work / "opencode.json", settings)
            command = [
                self.launcher(agent),
                "run",
                "--format",
                "json",
                "--standalone",
                "--archived",
                "--auto",
                "--model",
                f"agentq/{model}",
            ]
            if session_id:
                command.extend(["--session", session_id])
            environment["AGENTQ_API_KEY"] = token

        with log.open("w", encoding="utf-8") as output:
            process = subprocess.Popen(
                command,
                cwd=work,
                env=environment,
                stdin=subprocess.PIPE,
                stdout=output,
                stderr=subprocess.STDOUT,
                text=True,
            )
            try:
                pending = prompt
                while True:
                    try:
                        process.communicate(pending, timeout=1)
                        break
                    except subprocess.TimeoutExpired:
                        # A later call keeps sending what the first one was given.
                        pending = None
                        if withdrawn():
                            raise Withdrawn from None
            except BaseException:
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                raise
        result = self.parse_reply(agent, log, process.returncode)
        self.report_rate_limit(grant, result)
        return result

    @staticmethod
    def parse_reply(agent, log, returncode):
        text = log.read_text(encoding="utf-8", errors="replace")
        result = {"returncode": returncode, "session_id": None, "text": text}
        objects = []
        if agent == "claude":
            try:
                objects = [json.loads(text)]
            except ValueError:
                pass
        else:
            for line in text.splitlines():
                try:
                    value = json.loads(line)
                except ValueError:
                    continue
                if isinstance(value, dict):
                    objects.append(value)
        answers = []
        retry_times = []
        for value in objects:
            if agent == "claude":
                result["session_id"] = value.get("session_id") or result["session_id"]
                if value.get("result"):
                    answers.append(str(value["result"]))
            elif agent == "codex":
                if value.get("type") == "thread.started":
                    result["session_id"] = value.get("thread_id")
                item = value.get("item", {})
                if item.get("type") == "agent_message" and item.get("text"):
                    answers.append(item["text"])
            else:
                result["session_id"] = value.get("sessionID") or result["session_id"]
                if value.get("type") == "text":
                    part = value.get("part", value)
                    if part.get("text"):
                        answers.append(part["text"])
                if value.get("type") == "retry" and value.get("nextRetryAt"):
                    retry_times.append(value["nextRetryAt"])
        if answers:
            result["answer"] = answers[-1]
        # The log also holds what the session read and wrote, so these words count only when it ended without an answer.
        if answers and returncode == 0:
            result["interrupted"] = False
            return result
        lowered = text.lower()
        result["interrupted"] = bool(
            re.search(
                r"max_output_tokens|response\.incomplete|incomplete response|"
                r"truncated|stream (?:closed|ended|interrupted)|session interrupted|"
                r"connection (?:closed|reset|error)|unexpected eof|broken stream|"
                r"network error|socket hang up",
                lowered,
            )
        )
        if "429" in text or "too many requests" in lowered or "rate limit" in lowered:
            result["rate_limited"] = True
            match = re.search(
                r"retry(?:ing)?(?:[ -]after| in)?[ :]+([0-9]+(?:\.[0-9]+)?)",
                lowered,
            )
            result["retry_after"] = float(match.group(1)) if match else 0
            if retry_times:
                newest = max(float(value) for value in retry_times)
                if newest > 1e12:
                    newest /= 1000
                result["retry_after"] = max(0, newest - time.time())
        return result

    def report_rate_limit(self, grant, result):
        if not result.get("rate_limited"):
            return
        queue_path = (
            Path(self.configuration["home"]) / ".config" / "boxq" / "queue.toml"
        )
        try:
            with queue_path.open("rb") as stream:
                queue = tomllib.load(stream)
        except (OSError, tomllib.TOMLDecodeError):
            return
        if queue.get("pools", {}).get(grant["pool"], {}).get("kind") != "paid":
            return
        try:
            boxq = load_boxq(self.configuration["boxqModule"])
            response = boxq.single_request(
                os.environ.get(
                    "BOXQ_SOCKET",
                    Path(self.configuration["home"])
                    / ".local/state/boxq/boxq.sock",
                ),
                {
                    "command": "rate-limit",
                    "pool": grant["pool"],
                    "retry_after": result.get("retry_after", 0),
                },
            )
            if response.get("error"):
                raise RunError(response["error"])
        except Exception as error:
            print(f"agentq: could not report a paid rate limit: {error}", file=sys.stderr)

    def check_environment(self, ticket, root):
        return {
            **os.environ,
            "AGENTQ_TICKET": ticket.id,
            "AGENTQ_TICKET_ROOT": str(root),
            "AGENTQ_WORKSPACE": str(self.project),
        }

    def run_check(self, ticket, root=None):
        root = root or self.work_root(ticket)
        changed_spec, changed_touches = self.drift(ticket)
        if changed_spec:
            self.request_replan(
                ticket,
                "Served spec parts changed: " + ", ".join(changed_spec),
                changed_spec,
            )
        if changed_touches:
            self.rebase(ticket)
            raise ReplanRequired(
                "Touches changed on the target branches; the branch was brought "
                "up to date and must be planned again: " + ", ".join(changed_touches)
            )
        repositories = self.work_repositories(ticket)
        cwd = root / repositories[0] if len(repositories) == 1 else root
        log = self.run_directory(ticket) / "check.log"
        strays = self.strays(ticket)
        if strays:
            tickets.atomic_write(log, "Changed outside the ticket's Touches, so put these back:\n" + "\n".join(strays))
            return False, output_tail(log)
        with log.open("w", encoding="utf-8") as output:
            process = subprocess.run(
                [self.bash, "-c", ticket.check],
                cwd=cwd,
                env=self.check_environment(ticket, root),
                stdout=output,
                stderr=subprocess.STDOUT,
                check=False,
            )
        return process.returncode == 0, output_tail(log)

    def record_first_try(self, ticket, passed):
        if ticket.data.get("first-try-recorded"):
            return
        self.store.update(
            ticket.id,
            lambda current: current.data.update({"first-try-recorded": True}),
        )
        self.count_first_try(ticket.kind, passed)

    def count_first_try(self, kind, passed):
        entry, notify = tickets.FirstTryStats(self.project).record(kind, passed)
        if notify:
            self.notice(
                self.project,
                f"First-try checks for task kind {kind} pass "
                f"{entry['passes']} of {entry['attempts']} times "
                f"({entry['pass-rate']:.0%}). Decide what should handle this kind; "
                "agentq will not change models by itself.",
                f"stats:{self.project}:{kind}:{entry['attempts']}",
            )

    def execute(self, ticket, grant):
        ticket = self.ensure_targets(ticket)
        changed_spec, changed_touches = self.drift(ticket)
        if changed_spec:
            self.request_replan(
                ticket,
                "Served spec parts changed before start: " + ", ".join(changed_spec),
            )
        if changed_touches:
            raise ReplanRequired(
                "Touches changed on their target branches before start: "
                + ", ".join(changed_touches)
            )
        self.prepare(ticket)

        while True:
            # A session that ended without an answer has made no attempt to grade.
            for broken in range(1, BROKEN_REPLIES + 1):
                ticket = self.store.get(ticket.id)
                attempts = int(ticket.data.get("attempts", 0))
                reply = self.launch(ticket, grant, retry=attempts > 0)
                if reply.get("answer") and not reply["interrupted"]:
                    break
                if broken == BROKEN_REPLIES:
                    raise RunError(
                        f"the model's session broke off {broken} times: {reply['text'][-500:]}"
                    )
                time.sleep(max(reply.get("retry_after", 0), 15 * 2**broken))
            self.commit(ticket)
            wanted = NEEDS_FILES.search(reply["answer"])
            if wanted:
                # Not a failed attempt: only the caller may widen the Touches, so no retry can help.
                account = reply["answer"][-1500:]
                self.store.update(ticket.id, lambda current: current.append_note(f"The session stopped: {account}"))
                return "failed", (
                    f"A proper fix needs files outside the Touches: {wanted[1].strip()}\n"
                    "Widen the Touches and replan, or do it yourself."
                )
            passed, evidence = self.run_check(ticket)
            ticket = self.store.get(ticket.id)
            attempts = int(ticket.data.get("attempts", 0)) + 1

            def count(current):
                current.data["attempts"] = attempts
                current.append_note(
                    f"Attempt {attempts} {'passed' if passed else 'failed'} its Check. "
                    f"The session's account: {reply['answer'][-1500:]}"
                )

            self.store.update(ticket.id, count)
            if passed:
                self.record_first_try(ticket, True)
                return "review", (
                    f"Check passed on attempt {attempts}: `{ticket.check}`. "
                    f"Evidence is in {self.runs / ticket.id / 'check.log'}; review waits."
                )
            self.record_first_try(ticket, False)
            if attempts < ATTEMPTS:
                if attempts == ATTEMPTS - 1:
                    # The last try is a new session's, which reads what the first one tried.
                    self.forget_session(ticket)
                continue
            return "failed", (
                f"Check {attempts} failed. Command: `{ticket.check}`. "
                f"Output:\n{evidence}"
            )

    def forget_session(self, ticket):
        for reply in self.replies(ticket):
            reply.unlink()
        self.store.update(ticket.id, lambda current: current.data.pop("session", None))

    def notice(self, workspace, text, key):
        digest = hashlib.sha256(str(key).encode("utf-8")).hexdigest()[:32]
        request = json.dumps(
            {"action": "post", "nonce": digest, "text": text[:16000]}
        ).encode("utf-8")
        client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        client.settimeout(15)
        try:
            client.connect(self.configuration["noticeSocket"])
            client.sendall(request)
            client.shutdown(socket.SHUT_WR)
            response = b""
            while not response.endswith(b"\n"):
                part = client.recv(65536)
                if not part:
                    break
                response += part
            if response:
                value = json.loads(response)
                if value.get("status") not in {"sent"}:
                    raise RunError(str(value))
        except (OSError, ValueError, RunError) as error:
            print(f"agentq: notice could not be posted: {error}", file=sys.stderr)
        finally:
            client.close()

    def replan_notice(self, identifier, error):
        self.notice(
            self.project,
            f"Ticket {identifier} has to be planned again: {str(error)[:2000]}\n"
            f"Bring it up to date, then: agentq --workspace {self.project} replan {identifier}",
            f"replan:{self.project}:{identifier}:{time.time_ns()}",
        )

    def review_notice(self, ticket):
        self.notice(
            self.project,
            f"Ticket {ticket.id} passed its Check and waits for review in {self.project}.\n"
            f"Read it with: agentq --workspace {self.project} diff {ticket.id}\n"
            f"After reading: agentq --workspace {self.project} approve {ticket.id}",
            f"review:{self.project}:{ticket.id}:{ticket.data.get('attempts')}",
        )

    def diff(self, ticket):
        root = self.work_root(ticket)
        chunks = []
        for name in self.work_repositories(ticket):
            checkout = root / name
            if checkout.exists():
                result = self.run_git(
                    checkout,
                    "diff",
                    f"{ticket.targets[name]}...{self.branch(ticket)}",
                )
                chunks.append(f"## {name}\n\n{result.stdout}")
        return "\n".join(chunks)

    def approve(self, identifier, reviewer):
        ticket = self.store.get(identifier)
        if not ticket.data.get("awaiting-review"):
            raise RunError(f"{identifier} is not waiting for review")
        expected = ticket.data.get("reviewer")
        if expected and reviewer not in {expected, self.configuration["person"]}:
            raise RunError(f"{identifier} names reviewer {expected}")
        self.store.update(
            identifier,
            lambda current: current.data.update(
                {
                    "approval": {"at": tickets.utc_now(), "reviewer": reviewer},
                    "awaiting-review": False,
                }
            ),
        )

    def project_checks(self):
        return self.store.configuration.get("checks", ["project check"])

    def merge_commit(self, source, ticket, target, branch):
        message = (
            f"agentq: {ticket.title}\n\n{ticket.goal}\n\n"
            f"Ticket: {ticket.id}\n\n{ticket.notes}"
        )
        current = self.run_git(
            source, "symbolic-ref", "--quiet", "--short", "HEAD", check=False
        ).stdout.strip()
        if current == target:
            self.run_git(source, "merge", "--no-ff", "-m", message, branch)
            return self.run_git(source, "rev-parse", "HEAD").stdout.strip()
        old = self.run_git(source, "rev-parse", target).stdout.strip()
        new = self.run_git(source, "rev-parse", branch).stdout.strip()
        tree = self.run_git(source, "show", "-s", "--format=%T", new).stdout.strip()
        commit = self.run_git(
            source, "commit-tree", tree, "-p", old, "-p", new, "-m", message
        ).stdout.strip()
        self.run_git(source, "update-ref", f"refs/heads/{target}", commit, old)
        return commit

    def preserve_spec_history(self, ticket):
        destination = self.store.state / "spec-history" / ticket.id
        for index, part in enumerate(ticket.spec):
            path = destination / f"{index:03d}.md"
            try:
                tickets.atomic_write(path, tickets.spec_text(self.project, part))
            except tickets.TicketError as error:
                tickets.atomic_write(path, str(error))

    def remove_work(self, ticket):
        root = self.work_root(ticket)
        for name, source in self.repositories().items():
            checkout = root / name
            if (checkout / ".git").exists():
                self.run_git(source, "worktree", "remove", "--force", str(checkout))
            self.run_git(source, "branch", "-D", self.branch(ticket), check=False)
        shutil.rmtree(root, ignore_errors=True)
        shutil.rmtree(self.runs / ticket.id, ignore_errors=True)

    def merge(self, identifier):
        with self.store.merge_lock():
            ticket = self.store.get(identifier)
            if not ticket.data.get("approval"):
                raise RunError(f"{identifier} has not been reviewed")
            pending = ticket.data.get("merged-pending")
            if pending is None:
                changed_spec, changed_touches = self.drift(ticket)
                if changed_spec:
                    self.request_replan(
                        ticket,
                        "Served spec parts changed before merge: "
                        + ", ".join(changed_spec),
                        changed_spec,
                    )
                if changed_touches:
                    self.rebase(ticket)
                    raise ReplanRequired(
                        "Touches changed before merge; the branch was brought up "
                        "to date and must be planned again: "
                        + ", ".join(changed_touches)
                    )
                self.rebase(ticket)
                passed, evidence = self.run_check(ticket)
                if not passed:
                    raise RunError(f"the post-rebase Check failed:\n{evidence}")
                # Checked for every repository first, so that none is merged while another can't be. Git itself refuses to
                # overwrite an untracked file.
                for name in self.work_repositories(ticket):
                    source = self.repositories()[name]
                    head = self.run_git(source, "symbolic-ref", "--quiet", "--short", "HEAD", check=False).stdout.strip()
                    if (
                        head == ticket.targets[name]
                        and self.run_git(source, "status", "--porcelain", "--untracked-files=no").stdout
                    ):
                        raise RunError(f"cannot merge in {source}: its target checkout has uncommitted changes")
                commits = {}
                for name in self.work_repositories(ticket):
                    commits[name] = self.merge_commit(
                        self.repositories()[name],
                        ticket,
                        ticket.targets[name],
                        self.branch(ticket),
                    )
                _, hashes = self.current_fingerprints(ticket)
                pending = {"commits": commits, "hashes": hashes}
                self.store.update(
                    identifier,
                    lambda current: current.data.update({"merged-pending": pending}),
                )

            for check in self.project_checks():
                result = subprocess.run(
                    [self.bash, "-c", check],
                    cwd=self.project,
                    capture_output=True,
                    check=False,
                    text=True,
                )
                if result.returncode != 0:
                    raise RunError(
                        f"whole-project check {check!r} failed after the merge:\n"
                        f"{(result.stdout + result.stderr)[-16000:]}"
                    )
            ticket = self.store.get(identifier)
            self.preserve_spec_history(ticket)
            self.store.close(
                identifier, pending["hashes"], pending["commits"]
            )
            self.remove_work(ticket)

    def recheck_diff(self, head):
        chunks = []
        history = self.store.state / "spec-history" / head.id
        for index, part in enumerate(head.spec):
            snapshot = history / f"{index:03d}.md"
            old = snapshot.read_text(encoding="utf-8") if snapshot.exists() else ""
            try:
                current = tickets.spec_text(self.project, part)
            except tickets.TicketError as error:
                chunks.append(str(error))
                continue
            chunks.extend(
                difflib.unified_diff(
                    old.splitlines(),
                    current.splitlines(),
                    fromfile=f"closed:{part}",
                    tofile=f"current:{part}",
                    lineterm="",
                )
            )
        commits = head.data.get("merged-commits", {})
        for touch in head.touches:
            repository, path = tickets.split_touch(touch)
            if repository not in commits:
                continue
            result = self.run_git(
                self.repositories()[repository],
                "diff",
                commits[repository],
                head.targets[repository],
                "--",
                path,
            )
            if result.stdout:
                chunks.append(result.stdout)
        return "\n".join(chunks)

    def detached_check(self, head, root):
        repositories = self.work_repositories(head)
        try:
            for name in repositories:
                self.run_git(
                    self.repositories()[name],
                    "worktree",
                    "add",
                    "--detach",
                    str(root / name),
                    head.targets[name],
                )
            cwd = root / repositories[0] if len(repositories) == 1 else root
            result = subprocess.run(
                [self.bash, "-c", head.check],
                cwd=cwd,
                env=self.check_environment(head, root),
                capture_output=True,
                check=False,
                text=True,
            )
            return result.returncode == 0, (result.stdout + result.stderr)[-16000:]
        finally:
            for name in repositories:
                if (root / name).exists():
                    self.run_git(
                        self.repositories()[name],
                        "worktree",
                        "remove",
                        "--force",
                        str(root / name),
                        check=False,
                    )

    def scan_closed(self):
        state_path = self.store.state / "rechecks.json"
        state = read_json(state_path, {})
        for head in self.store.closed_heads():
            try:
                spec, touches = self.current_fingerprints(head)
            except (RunError, tickets.TicketError):
                spec, touches = {}, {}
            trigger = hashlib.sha256(
                json.dumps(
                    {"spec": spec, "touches": touches}, sort_keys=True
                ).encode("utf-8")
            ).hexdigest()
            if state.get(head.id, {}).get("trigger") == trigger:
                continue
            spec_changed = bool(
                tickets.changed_keys(head.data.get("spec-hashes", {}), spec)
            )
            touches_changed = bool(
                tickets.changed_keys(head.data.get("merged-hashes", {}), touches)
            )
            if not spec_changed and not touches_changed:
                state[head.id] = {"trigger": trigger}
                continue
            (self.store.state / "rechecks").mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(
                prefix=f"{head.id}-", dir=self.store.state / "rechecks"
            ) as temporary:
                passed, evidence = self.detached_check(head, Path(temporary))
            created = None
            if spec_changed or not passed:
                difference = self.recheck_diff(head)
                body = f"""# Re-check {head.id}

## Goal

Re-check the finished work in {head.id} against the current served spec parts and files.
The finished ticket remains closed and unchanged.

## Spec parts

{chr(10).join(f'- {part}' for part in head.spec)}

## Touches

{chr(10).join(f'- {touch}' for touch in head.touches)}

## Check

```sh
{head.check}
```

## Notes

**{tickets.utc_now()}** Created because the served spec moved or the current code failed the closed ticket's Check.

{ difference }

Current Check output:

{evidence}
"""
                created = tickets.create_ticket(
                    self.store,
                    self.configuration["ticket"],
                    f"Re-check {head.id}",
                    {
                        "kind": head.kind,
                        "priority": head.priority,
                        "role": head.role,
                        "spec": head.spec,
                        "spec-hashes": spec,
                        "targets": head.targets,
                        "touch-hashes": touches,
                        "touches": head.touches,
                    },
                    body,
                )
            state[head.id] = {
                "ticket": created.id if created else None,
                "trigger": trigger,
            }
            write_json(state_path, state)
        write_json(state_path, state)


def priority_level(ticket):
    if ticket.data.get("level"):
        return ticket.data["level"]
    return {0: "high", 1: "high", 2: "normal", 3: "low", 4: "low"}.get(
        ticket.priority, "normal"
    )


def renew_claims(store, identifier, holder, stop, lost):
    while not stop.wait(60):
        try:
            if not store.renew(identifier, holder):
                lost.set()
                return
        except Exception as error:
            print(f"agentq: claim renewal failed for {identifier}: {error}", file=sys.stderr)
            lost.set()
            return


def release_queue(boxq, client, configuration, project, worker, task, role, kind):
    try:
        client.release()
    except Exception:
        replacement = boxq.Client(project, worker)
        try:
            replacement.hold(task, role, kind)
            replacement.release()
        finally:
            replacement.close()


def work_ticket(configuration, workspace, identifier):
    runner = Runner(configuration, workspace)
    holder = uuid.uuid4().hex
    # The queue comes first: without it the ticket would stay claimed by nobody for an hour.
    boxq = load_boxq(configuration["boxqModule"])
    worker = re.sub(r"[^a-z0-9-]", "-", f"agentq-{identifier}-{holder[:8]}")
    client = boxq.Client(runner.project.name, worker)
    ticket = runner.store.claim(identifier, holder)
    if ticket is None:
        client.close()
        return 0
    stop = threading.Event()
    lost = threading.Event()
    renewal = threading.Thread(
        target=renew_claims,
        args=(runner.store, identifier, holder, stop, lost),
        daemon=True,
    )
    renewal.start()
    outcome = None
    note = None
    try:
        offer = {
            "id": ticket.id,
            "kind": ticket.kind,
            "level": priority_level(ticket),
            "queued": time.time(),
            "role": ticket.role,
        }
        grant = None
        while grant is None and not lost.is_set():
            grant = client.want([offer], wait=60)
        if grant is None:
            raise RunError("the ticket claim was lost while waiting for boxq")
        outcome, note = runner.execute(ticket, grant)
        runner.store.release(identifier, holder, outcome, note)
        if outcome == "review":
            runner.review_notice(runner.store.get(identifier))
        elif outcome == "failed":
            runner.notice(
                runner.project,
                f"Ticket {identifier} failed and waits for its person.\n{note}",
                f"failed:{runner.project}:{identifier}:{time.time_ns()}",
            )
    except ReplanRequired as error:
        outcome = "replan"
        runner.store.release(identifier, holder, outcome, str(error))
        runner.replan_notice(identifier, error)
    except Exception as error:
        outcome = "failed"
        runner.store.release(
            identifier,
            holder,
            outcome,
            f"The runner stopped the ticket: {error}",
        )
        runner.notice(
            runner.project,
            f"Ticket {identifier} needs attention: {error}",
            f"error:{runner.project}:{identifier}:{time.time_ns()}",
        )
        print(f"agentq: {identifier}: {error}", file=sys.stderr)
    finally:
        stop.set()
        renewal.join()
        try:
            release_queue(
                boxq,
                client,
                configuration,
                runner.project.name,
                worker,
                ticket.id,
                ticket.role,
                ticket.kind,
            )
        except Exception as error:
            print(f"agentq: queue release failed for {identifier}: {error}", file=sys.stderr)
        client.close()
    return 0 if outcome in {"review", "replan"} else 1


def question_paths(workspace, identifier):
    directory = Path(workspace) / "agentq" / "questions"
    return directory / f"{identifier}.json", directory / f"{identifier}.result.json"


def work_question(configuration, workspace, identifier):
    """Answers one question: a session that sees only a copy of its material, and one more try if its answer is false."""
    runner = Runner(configuration, workspace)
    request_path, result_path = question_paths(runner.project, identifier)
    request = read_json(request_path)
    # Outside the workspace, whose assembled instructions an agent would otherwise read on its own.
    work = Path(configuration["workspace"]) / ".questions" / identifier
    boxq = load_boxq(configuration["boxqModule"])
    worker = f"agentq-{identifier}"
    client = boxq.Client(runner.project.name, worker)

    def withdrawn():
        # Whoever asked takes the question back by removing its request.
        return not request_path.exists()

    try:
        material = work / "material"
        # A box that restarts mid-answer leaves the folder and the session's replies; the session goes on from there.
        replies = sorted(work.glob("reply-*.log"))
        if not replies:
            shutil.rmtree(work, ignore_errors=True)
            material.mkdir(parents=True, mode=0o700)
            questions.copy_material(runner.project, request["sees"], material, runner.git)
            # What the answer is compared with stays out of the session's reach.
            shutil.copytree(material, work / "original")
            (material / ".agentq").mkdir()
            (material / ".agentq" / "question.md").write_text(request["brief"], encoding="utf-8")

        offer = {
            "id": identifier,
            "kind": "question",
            "level": {0: "high", 1: "high", 3: "low", 4: "low"}.get(request["priority"], "normal"),
            "queued": request["asked"],
            "role": request["role"],
        }
        grant = None
        while grant is None:
            grant = client.want([offer], wait=60)
            if withdrawn():
                raise Withdrawn
        agent = runner.store.configuration.get("roleAgents", {}).get(request["role"]) or "opencode"
        prompt = questions.prompt(request)
        # A shutdown can leave a later reply that names no session.
        found = (runner.parse_reply(agent, reply, 1)["session_id"] for reply in reversed(replies))
        session_id = next((name for name in found if name), None)
        resumed = session_id is not None
        if resumed:
            prompt = "You were cut off. Go on where you were, and answer.\n\n" + prompt
        broken = 0
        answers = 0
        while answers < 2:
            log = work / f"reply-{time.time_ns()}.log"
            reply = runner.session(agent, grant, material, prompt, log, session_id, withdrawn)
            if not reply.get("answer") or reply["interrupted"]:
                broken += 1
                if broken == 5:
                    raise RunError("the model's reply broke off five times: " + reply["text"][-500:])
                if resumed:
                    # The old session can't be taken up; start over.
                    session_id, prompt, resumed = None, questions.prompt(request), False
                time.sleep(30)
                continue
            resumed = False
            answers += 1
            answer, faults = questions.check_answer(reply["answer"], request["answer"], work / "original")
            if answers == 1:
                runner.count_first_try("question", not faults)
            if not faults:
                break
            session_id = reply["session_id"]
            prompt = questions.again(faults)
            if session_id is None:
                prompt = questions.prompt(request) + "\n---\n\nYour first answer:\n\n" + answer + "\n\n" + prompt
        write_json(result_path, {"answer": answer, "faults": faults})
    except Withdrawn:
        return 0
    except Exception as error:
        write_json(result_path, {"error": str(error)})
        print(f"agentq: {identifier}: {error}", file=sys.stderr)
        return 1
    finally:
        try:
            release_queue(
                boxq, client, configuration, runner.project.name, worker, identifier, request["role"], "question"
            )
        except Exception as error:
            print(f"agentq: queue release failed for {identifier}: {error}", file=sys.stderr)
        client.close()
        shutil.rmtree(work, ignore_errors=True)
    return 0


def mark_replan(store, identifier, error):
    def change(ticket):
        ticket.data.pop("claim", None)
        ticket.data["status"] = "open"
        ticket.data["replan"] = True
        ticket.data.pop("approval", None)
        ticket.append_note(str(error))

    store.update(identifier, change)


def spawn(configuration, workspace, *what):
    return subprocess.Popen(
        [
            configuration["python"],
            str(Path(__file__).resolve()),
            "--config",
            configuration["path"],
            "work",
            "--workspace",
            str(workspace),
            *what,
        ],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=None,
        start_new_session=True,
    )


def process_workspace(configuration, workspace, children):
    runner = Runner(configuration, workspace)
    runner.store.expire_claims()
    runner.scan_closed()
    for error in runner.store.dependency_errors():
        print(f"agentq: {workspace}: {error}", file=sys.stderr)
    for ticket in runner.store.approved():
        try:
            runner.merge(ticket.id)
        except ReplanRequired as error:
            mark_replan(runner.store, ticket.id, error)
            runner.replan_notice(ticket.id, error)
        except Exception as error:
            runner.store.update(
                ticket.id,
                lambda current: current.data.update({"merge-blocked": str(error)}),
            )
            runner.notice(
                runner.project,
                f"Ticket {ticket.id} could not finish merging: {error}",
                f"merge:{runner.project}:{ticket.id}:{time.time_ns()}",
            )
    for ticket in runner.store.ready():
        if ticket.id in children:
            continue
        children[ticket.id] = spawn(configuration, workspace, "--ticket", ticket.id)
    for request in sorted((runner.store.state / "questions").glob("question-*.json")):
        identifier = request.name.removesuffix(".json")
        if (
            request.name.endswith(".result.json")
            or identifier in children
            or question_paths(workspace, identifier)[1].exists()
        ):
            continue
        children[identifier] = spawn(configuration, workspace, "--question", identifier)


def serve(configuration, once=False):
    children = {}
    while True:
        for identifier, process in list(children.items()):
            if process.poll() is not None:
                del children[identifier]
        for workspace in discover_workspaces(Path(configuration["workspace"])):
            try:
                process_workspace(configuration, workspace, children)
            except Exception as error:
                print(f"agentq: {workspace}: {error}", file=sys.stderr)
        if once:
            for process in children.values():
                process.wait()
            return 0
        time.sleep(2)


def status(configuration, workspace):
    roots = [Path(workspace)] if workspace else discover_workspaces(Path(configuration["workspace"]))
    document = {}
    for root in roots:
        store = tickets.Workspace(root)
        document[str(root)] = {
            "dependency-errors": store.dependency_errors(),
            "first-try": tickets.FirstTryStats(root).all(),
            "tickets": [
                {
                    "approval": ticket.data.get("approval"),
                    "attempts": ticket.data.get("attempts", 0),
                    "claim": ticket.data.get("claim"),
                    "failed": ticket.data.get("failed", False),
                    "id": ticket.id,
                    "merge-blocked": ticket.data.get("merge-blocked"),
                    "planned": "touch-hashes" in ticket.data,
                    "priority": ticket.priority,
                    "replan": ticket.data.get("replan", False),
                    "status": ticket.status,
                    "waiting-for-review": ticket.data.get("awaiting-review", False),
                }
                for ticket in store.tickets()
            ],
        }
    print(json.dumps(document, indent=2, sort_keys=True))


def replan(configuration, workspace, identifier):
    runner = Runner(configuration, workspace)
    ticket = runner.store.get(identifier)
    if ticket.data.get("claim") and not tickets.claim_expired(ticket.data):
        raise RunError("a live session still holds this ticket")
    ticket = runner.ensure_targets(ticket)
    spec, touches = runner.current_fingerprints(ticket)
    for reply in runner.replies(ticket):
        reply.unlink()

    def change(current):
        for key in (
            "approval",
            "awaiting-review",
            "failed",
            "first-try-recorded",
            "merge-blocked",
            "merged-pending",
            "replan",
            "session",
        ):
            current.data.pop(key, None)
        current.data["attempts"] = 0
        current.data["status"] = "open"
        current.append_note("Replanned against the current spec parts and target files.")

    runner.store.update(identifier, change)
    runner.store.stamp(runner.store.get(identifier), spec, touches)


def retry(configuration, workspace, identifier):
    store = tickets.Workspace(workspace)

    def change(ticket):
        if ticket.data.get("replan"):
            raise RunError("a changed plan must be accepted with agentq replan")
        for key in ("failed", "merge-blocked"):
            ticket.data.pop(key, None)
        ticket.data["status"] = "open" if not ticket.data.get("approval") else "in_progress"
        ticket.append_note("Cleared for another run after a person inspected the failure.")

    store.update(identifier, change)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", default="/etc/agentq/config.json")
    parser.add_argument("--workspace")
    commands = parser.add_subparsers(dest="action", required=True)
    run = commands.add_parser("run")
    run.add_argument("--once", action="store_true")
    commands.add_parser("status")
    work = commands.add_parser("work")
    work.add_argument("--workspace", required=True)
    kinds = work.add_mutually_exclusive_group(required=True)
    kinds.add_argument("--question")
    kinds.add_argument("--ticket")
    for name in ("approve", "diff", "replan", "retry"):
        command = commands.add_parser(name)
        command.add_argument("ticket")
        if name == "approve":
            command.add_argument("--reviewer")
    arguments = parser.parse_args()
    configuration = read_json(arguments.config)
    configuration["path"] = arguments.config

    if arguments.action == "run":
        return serve(configuration, arguments.once)
    if arguments.action == "status":
        status(configuration, arguments.workspace)
        return 0
    if arguments.action == "work" and arguments.question:
        return work_question(configuration, arguments.workspace, arguments.question)
    if arguments.action == "work":
        return work_ticket(configuration, arguments.workspace, arguments.ticket)

    if not arguments.workspace:
        raise RunError(f"{arguments.action} requires --workspace")
    runner = Runner(configuration, arguments.workspace)
    if arguments.action == "approve":
        runner.approve(
            arguments.ticket, arguments.reviewer or configuration["person"]
        )
    elif arguments.action == "diff":
        print(runner.diff(runner.store.get(arguments.ticket)))
    elif arguments.action == "replan":
        replan(configuration, arguments.workspace, arguments.ticket)
    else:
        retry(configuration, arguments.workspace, arguments.ticket)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RunError, tickets.TicketError, OSError, ValueError) as error:
        print(f"agentq: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
