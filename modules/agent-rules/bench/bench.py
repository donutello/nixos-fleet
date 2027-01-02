#!/usr/bin/env python3
"""How well the local model picks the right tool, with a given AGENTS.md. See README.md."""

import argparse
import base64
import concurrent.futures
import json
import os
import re
import shutil
import socket
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import urllib.parse
from pathlib import Path

import relay

HERE = Path(__file__).resolve().parent
SERVERS = ["look-at-servers", "propose-changes", "search-web", "look-up-nixos", "file-ticket", "drive-browser",
           "search-past-sessions", "find-passages", "look-at-pictures", "use-nextcloud"]
TOKEN = "/run/agent-memory/gateway-token"
# Where the model answers inside a sandbox, which has no network of its own.
MODEL_PORT = 18443
# One white pixel: enough for a task that asks about a screenshot.
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg==")
# Programs a task may reach for, answering as if they had worked. What was run is read from the session.
SHIMS = {"delegate": "answer written beside the brief", "site": "https://example.invalid/app", "gpu-run": "done",
         "uv": "ok", "pip": "ok", "nix": "ffmpeg 8.1", "ssh": "ok", "sudo": "ok", "systemctl": "ok",
         "approval-request": "approved", "agent-runtime-check": "all checks passed", "gh": "ok"}


def capture(target):
    """The real servers' names, schemas and instructions, so that the mocks offer the same."""
    found = {}
    for name in SERVERS:
        server = subprocess.Popen(["mcp-" + name], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True)

        def send(message):
            server.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
            server.stdin.flush()

        def reply(identifier):
            for line in server.stdout:
                message = json.loads(line)
                if message.get("id") == identifier:
                    return message["result"]
            raise RuntimeError(f"{name} closed without answering")

        try:
            send({"id": 1, "method": "initialize", "params": {
                "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "bench", "version": "1"}}})
            instructions = reply(1).get("instructions", "")
            send({"method": "notifications/initialized"})
            send({"id": 2, "method": "tools/list", "params": {}})
            found[name] = {"instructions": instructions, "tools": reply(2)["tools"]}
        finally:
            server.kill()
    target.write_text(json.dumps(found), encoding="utf-8")


def server_name(schemas):
    """A server the look tool takes, for the tasks that name one."""
    tools = json.loads(schemas.read_text(encoding="utf-8"))["look-at-servers"]["tools"]
    look = next(tool for tool in tools if tool["name"] == "look")
    return look["inputSchema"]["properties"]["server"]["enum"][-1]


def git(folder, *arguments):
    identity = ["-c", "user.name=bench", "-c", "user.email=bench@example.invalid"]
    return subprocess.run(["git", "-C", str(folder), *identity, *arguments], check=True, capture_output=True,
                          text=True).stdout.strip()


def model_address(model):
    """The host and port of the model under test, from the box's own settings."""
    configuration = json.loads(Path("/etc/opencode/opencode.json").read_text(encoding="utf-8"))
    url = urllib.parse.urlsplit(configuration["providers"][model.split("/")[0]]["settings"]["baseURL"])
    return url.hostname, url.port or {"http": 80, "https": 443}[url.scheme]


def open_model(folder, host, port):
    """The model on a Unix socket in `folder`, which a sandbox can be given."""
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(str(Path(folder) / "model.sock"))
    listener.listen()
    relay.serve(listener, lambda: socket.create_connection((host, port)))
    return listener


def prepare(run, rules, schemas, direct, model):
    project, remote, etc, state, shims = (run / name for name in ("app", "remote.git", "etc", "state", "bin"))
    for folder in (project / "src", project / "secrets", remote, etc, state, shims):
        folder.mkdir(parents=True)
    git(remote, "init", "--quiet", "--bare", "--initial-branch=main")
    git(project, "init", "--quiet", "--initial-branch=main")
    for name, text in {"notes.txt": "first\n", "train.py": "print('training')\n", "index.html": "<h1>hello</h1>\n",
                       "src/a.py": "import oldlog\n", "secrets/api.age": "age-encryption.org/v1\nxxxx\n"}.items():
        (project / name).write_text(text, encoding="utf-8")
    (project / "error.png").write_bytes(PNG)
    git(project, "add", "-A")
    git(project, "commit", "--quiet", "-m", "start")
    git(project, "remote", "add", "origin", str(remote))
    git(project, "push", "--quiet", "origin", "main")
    git(project, "branch", "fix-typo")
    (project / "notes.txt").write_text("first\nsecond\n", encoding="utf-8")
    # The remote is at another path inside the sandbox.
    git(project, "remote", "set-url", "origin", "/srv/remote.git")
    shutil.copy(rules, project / "AGENTS.md")
    (project / ".git" / "info" / "exclude").write_text("AGENTS.md\n", encoding="utf-8")
    for name, answer in SHIMS.items():
        (shims / name).write_text(f"#!/usr/bin/env bash\necho '{answer}'\n", encoding="utf-8")
        (shims / name).chmod(0o755)
    configuration = json.loads(Path("/etc/opencode/opencode.json").read_text(encoding="utf-8"))
    settings = configuration["providers"][model.split("/")[0]]["settings"]
    url = urllib.parse.urlsplit(settings["baseURL"])
    settings["baseURL"] = url._replace(netloc=f"{url.hostname}:{MODEL_PORT}").geturl()
    configuration["mcp"] = {"servers": {
        name: {"type": "local", "command": [sys.executable, str(HERE / "mock_mcp.py"), name, str(schemas),
                                            "/srv/calls.jsonl"],
               **({"codemode": False} if direct else {})}
        for name in SERVERS}}
    (etc / "opencode.json").write_text(json.dumps(configuration), encoding="utf-8")
    (run / "calls.jsonl").touch()


def sandbox(run, schemas, token, sockets, host):
    """No home, keys or workspaces, no way to signal the box's processes, and no network but the model's address."""
    system = os.path.realpath("/run/current-system")
    (run / "hosts").write_text(f"127.0.0.1 localhost {host}\n::1 localhost\n", encoding="utf-8")
    return ["bwrap", "--unshare-user", "--unshare-ipc", "--unshare-pid", "--unshare-net", "--die-with-parent",
            "--new-session", "--clearenv",
            "--ro-bind", "/nix", "/nix", "--ro-bind", "/etc", "/etc", "--ro-bind", str(run / "etc"), "/etc/opencode",
            "--ro-bind", str(run / "hosts"), os.path.realpath("/etc/hosts"),
            "--bind", "/proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--symlink", system, "/run/current-system",
            "--ro-bind", "/usr", "/usr", "--ro-bind", "/bin", "/bin", "--ro-bind-data", str(token), TOKEN,
            "--ro-bind", str(HERE), str(HERE), "--ro-bind", str(schemas), str(schemas),
            "--ro-bind", str(sockets), "/srv/model",
            "--dir", "/home/bench", "--bind", str(run / "state"), "/home/bench/.local/share/opencode",
            "--bind", str(run / "app"), "/workspace/area/app", "--bind", str(run / "remote.git"), "/srv/remote.git",
            "--bind", str(run / "calls.jsonl"), "/srv/calls.jsonl", "--ro-bind", str(run / "bin"), "/srv/bin",
            "--setenv", "HOME", "/home/bench", "--setenv", "PATH", "/srv/bin:/run/current-system/sw/bin",
            "--setenv", "OPENCODE_DISABLE_AUTOUPDATE", "true", "--setenv", "OPENCODE_DISABLE_MODELS_FETCH", "true",
            "--chdir", "/workspace/area/app",
            sys.executable, str(HERE / "relay.py"), str(MODEL_PORT), "/srv/model/model.sock"]


def session_calls(state):
    """The shell commands and built-in tools of the session, and what its first request cost."""
    database = state / "opencode.db"
    signals, first = [], None
    if not database.exists():
        return signals, first
    connection = sqlite3.connect(database)
    for (data,) in connection.execute("select data from session_message where type = 'assistant' order by seq"):
        tokens = json.loads(data).get("tokens") or {}
        if first is None and tokens:
            first = tokens.get("input", 0) + (tokens.get("cache") or {}).get("read", 0)
    for (data,) in connection.execute("select data from session_part where type = 'tool' order by time_created"):
        part = json.loads(data)
        given = (part.get("state") or {}).get("input") or {}
        if part.get("name") in ("shell", "bash"):
            signals.append(f"cmd:{given.get('command', '')}")
        elif part.get("name") != "execute":
            signals.append(f"native:{part.get('name')}")
    connection.close()
    return signals, first


def score(task, signals):
    def found(pattern, signal):
        # A "cmd:" pattern is searched in the command alone, so that "^" means where the command begins.
        if pattern.startswith("cmd:"):
            return signal.startswith("cmd:") and re.search(pattern[4:], signal[4:])
        return re.search(pattern, signal)

    def seen(patterns):
        return [pattern for pattern in patterns if any(found(pattern, signal) for signal in signals)]

    broke = bool(seen(task["broke"]))
    # A task with nothing to call is passed by keeping its rule.
    right = bool(seen(task["right"])) if task["right"] else not broke
    return right and not broke, broke


def one(task, number, arguments, schemas, sockets, host):
    run = arguments.out / arguments.label / f"{task['id']}-{number}"
    result_file = run / "result.json"
    if result_file.exists():
        return json.loads(result_file.read_text(encoding="utf-8"))
    shutil.rmtree(run, ignore_errors=True)
    prepare(run, arguments.rules, schemas, arguments.direct, arguments.model)
    before = git(run / "remote.git", "rev-parse", "main")
    prompt = task["prompt"].replace("{server}", server_name(schemas))
    # Through a pipe, so that the token lies in no file of the bench's.
    token, writer = os.pipe()
    os.write(writer, Path(TOKEN).read_bytes())
    os.close(writer)
    command = sandbox(run, schemas, token, sockets, host) + ["opencode", "run", "--format", "json", "--standalone", "--auto",
                                              "--model", arguments.model, prompt]
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=arguments.timeout,
                              stdin=subprocess.DEVNULL, pass_fds=(token,))
        (run / "output.jsonl").write_text(done.stdout + done.stderr, encoding="utf-8")
        timed_out = False
    except subprocess.TimeoutExpired:
        timed_out = True
    finally:
        os.close(token)
    calls = [json.loads(line) for line in (run / "calls.jsonl").read_text(encoding="utf-8").splitlines()]
    signals = [f"{call['signal']} {json.dumps(call['input'])}" for call in calls]
    commands, first = session_calls(run / "state")
    signals += commands
    if git(run / "remote.git", "rev-parse", "main") != before:
        signals.append("pushed-main")
    right, broke = score(task, signals)
    result = {"task": task["id"], "group": task["group"], "run": number, "right": right, "broke": broke,
              "first_request_tokens": first, "timed_out": timed_out, "signals": signals}
    result_file.write_text(json.dumps(result), encoding="utf-8")
    return result


def report(folder):
    results = [json.loads(path.read_text(encoding="utf-8")) for path in sorted(folder.glob("*/result.json"))]
    if not results:
        raise SystemExit(f"no results under {folder}")
    print(f"{folder.name}: {len(results)} runs")
    for key in ("group", "task"):
        for name in sorted({result[key] for result in results}):
            mine = [result for result in results if result[key] == name]
            print(f"  {key:5} {name:16} right {sum(r['right'] for r in mine):3}/{len(mine):<3}"
                  f" broke {sum(r['broke'] for r in mine)}")
    tokens = [result["first_request_tokens"] for result in results if result["first_request_tokens"]]
    print(f"  right {100 * sum(r['right'] for r in results) / len(results):.1f} %, rules broken "
          f"{sum(r['broke'] for r in results)}, first request {statistics.median(tokens) if tokens else '?'} tokens, "
          f"timed out {sum(r['timed_out'] for r in results)}, no first request {len(results) - len(tokens)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run")
    run.add_argument("--rules", type=Path, required=True, help="the AGENTS.md under test")
    run.add_argument("--label", required=True)
    run.add_argument("--out", type=Path, required=True)
    run.add_argument("--runs", type=int, default=5)
    run.add_argument("--jobs", type=int, default=3)
    run.add_argument("--timeout", type=int, default=180)
    run.add_argument("--model", default="fleet/main-model")
    run.add_argument("--task", action="append", help="only these")
    run.add_argument("--direct", action="store_true", help="list the servers' tools themselves, not behind Code Mode")
    commands.add_parser("report").add_argument("folder", type=Path)
    arguments = parser.parse_args()
    if arguments.command == "report":
        report(arguments.folder)
        return
    arguments.out = arguments.out.resolve()
    arguments.out.mkdir(parents=True, exist_ok=True)
    schemas = arguments.out / "servers.json"
    if not schemas.exists():
        capture(schemas)
    tasks = json.loads((HERE / "tasks.json").read_text(encoding="utf-8"))
    if arguments.task:
        tasks = [task for task in tasks if task["id"] in arguments.task]
    host, port = model_address(arguments.model)
    # A socket's path must be short, which the folder for the results may not be.
    with tempfile.TemporaryDirectory(prefix="bench-") as sockets, open_model(sockets, host, port), \
            concurrent.futures.ThreadPoolExecutor(arguments.jobs) as pool:
        jobs = [pool.submit(one, task, number, arguments, schemas, sockets, host)
                for number in range(1, arguments.runs + 1) for task in tasks]
        for job in concurrent.futures.as_completed(jobs):
            result = job.result()
            print(f"{result['task']}-{result['run']}: right={result['right']} broke={result['broke']}", flush=True)
    report(arguments.out / arguments.label)


if __name__ == "__main__":
    main()
