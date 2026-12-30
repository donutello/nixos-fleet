#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
import urllib.request


MANAGED_FILES = (
    "/etc/claude-code/managed-settings.json",
    "/etc/codex/config.toml",
    "/etc/codex/requirements.toml",
    "/etc/opencode/opencode.json",
    "/etc/t3code/policy.json",
)


class CheckError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise CheckError(message)


def read_json(path):
    try:
        value = Path(path).read_text(encoding="utf-8")
        return json.loads(value)
    except (OSError, UnicodeError, ValueError) as error:
        raise CheckError(f"cannot read JSON from {path}: {error}") from error


def run_process(
    command,
    configuration,
    *,
    check=True,
    cwd=None,
    extra_environment=None,
    timeout=60,
):
    environment = dict(os.environ)
    environment.update(
        {
            "CLAUDE_CONFIG_DIR": str(Path(configuration["home"]) / ".claude"),
            "CODEX_HOME": str(Path(configuration["home"]) / ".codex"),
            "HOME": configuration["home"],
        }
    )
    if extra_environment:
        environment.update(extra_environment)
    try:
        result = subprocess.run(
            command,
            capture_output=True,
            check=False,
            cwd=cwd,
            env=environment,
            text=True,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise CheckError(f"could not run {command[0]}: {error}") from error
    if check and result.returncode != 0:
        detail = (result.stderr or result.stdout).strip()[-2000:]
        raise CheckError(
            f"{command[0]} failed with status {result.returncode}: {detail}"
        )
    return result


def default_project_folder(configuration):
    """Starts t3code's folder browser where the projects are, not in the home folder, unless someone chose a folder."""
    settings = Path(configuration["home"]) / ".t3" / "userdata" / "settings.json"
    try:
        values = json.loads(settings.read_text(encoding="utf-8")) if settings.exists() else {}
    except ValueError:
        return
    if "addProjectBaseDirectory" in values:
        return
    settings.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    temporary = settings.with_name("settings.json.new")
    temporary.write_text(json.dumps({**values, "addProjectBaseDirectory": configuration["workspace"]}), encoding="utf-8")
    temporary.replace(settings)


def link_personal_file(home, target):
    """The name people know it by leads to the file; what was there before is kept beside it."""
    name = home / ".agents" / "me.md"
    name.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if name.is_symlink():
        if os.readlink(name) == target:
            return
        name.unlink()
    elif name.exists():
        if not Path(target).exists():
            return
        name.rename(name.with_name("me.md.before-guard"))
    name.symlink_to(target)


def install(configuration):
    for value in configuration["statePaths"]:
        Path(value).mkdir(parents=True, exist_ok=True, mode=0o700)
    link_personal_file(Path(configuration["home"]), configuration["personalFile"])

    # A home from before CLAUDE_CONFIG_DIR was set has this file, with the login's account, beside the folder.
    previous = Path(configuration["home"]) / ".claude.json"
    current = Path(configuration["home"]) / ".claude" / ".claude.json"
    if previous.is_file() and not current.exists():
        shutil.copy2(previous, current)

    default_project_folder(configuration)


def check_managed_files(configuration):
    claude = read_json("/etc/claude-code/managed-settings.json")
    require(claude.get("autoMemoryEnabled") is False, "Claude private memory is enabled")
    require(claude["env"].get("CLAUDE_CODE_DISABLE_AUTO_MEMORY") == "1", "Claude memory override is absent")
    require(
        claude["permissions"].get("deny") == configuration["deniedClaudeTools"],
        "Claude's denied tools are not the ones this box sets",
    )
    require(claude["permissions"].get("defaultMode") == "bypassPermissions", "Claude would ask before it acts")
    require(claude["sandbox"].get("enabled") is False, "Claude's sandbox is on")

    with open("/etc/codex/requirements.toml", "rb") as stream:
        codex = tomllib.load(stream)
    require(codex.get("sandbox_mode") == "danger-full-access", "Codex's sandbox is on")
    require(codex.get("approval_policy") == "never", "Codex approval requests are not pinned off")
    require("danger-full-access" in codex.get("allowed_sandbox_modes", []), "Codex can't run without its sandbox")
    require(codex.get("allowed_approval_policies") == ["never"], "Codex allows another approval policy")
    for feature in ("memories", "multi_agent", "multi_agent_v2"):
        require(codex["features"].get(feature) is False, f"Codex feature {feature} is not pinned off")

    opencode = read_json("/etc/opencode/opencode.json")
    required_permissions = {
        ("external_directory", "deny", "*"),
        ("subagent", "deny", "*"),
    }
    actual_permissions = {
        (entry.get("action"), entry.get("effect"), entry.get("resource"))
        for entry in opencode.get("permissions", [])
    }
    require(required_permissions <= actual_permissions, "opencode's managed denials are incomplete")
    require(opencode.get("experimental", {}).get("home_memory") is False, "opencode private memory is enabled")
    require(opencode.get("update") == "disable", "opencode update checks are enabled")

    policy = read_json("/etc/t3code/policy.json")
    instances = policy["limits"]["providers"]["instances"]
    for agent in ("claudeAgent", "codex", "opencode"):
        require(instances[agent].get("locked") is True, f"t3code's {agent} launch is not locked")
        require(Path(instances[agent]["binaryPath"]).is_file(), f"t3code's {agent} wrapper is missing")


def check_claude(configuration):
    doctor = run_process(
        [configuration["commands"]["claude"], "doctor"],
        configuration,
        check=False,
        timeout=90,
    )
    require(
        "managed settings" in (doctor.stdout + doctor.stderr).lower(),
        "Claude doctor did not confirm the managed settings source",
    )


def check_codex(configuration):
    with tempfile.TemporaryDirectory(prefix="agent-runtime-codex-") as temporary:
        project = Path(temporary)
        (project / ".codex").mkdir()
        (project / ".codex" / "config.toml").write_text(
            'approval_policy = "on-request"\n'
            'sandbox_mode = "danger-full-access"\n\n'
            "[features]\n"
            "memories = true\n"
            "multi_agent = true\n"
            "multi_agent_v2 = true\n",
            encoding="utf-8",
        )
        result = run_process(
            [
                configuration["commands"]["codex"],
                "-c",
                f'projects={{{json.dumps(str(project))}={{trust_level="trusted"}}}}',
                "features",
                "list",
            ],
            configuration,
            check=False,
            cwd=project,
        )
    output = result.stdout + result.stderr
    if result.returncode != 0:
        # Codex refuses to run a trusted project that asks for more than the requirements allow.
        require("fall back" in output.lower(), f"Codex failed with a project override: {output.strip()}")
        return
    for feature in ("memories", "multi_agent", "multi_agent_v2"):
        line = next(
            (line for line in output.splitlines() if line.strip().startswith(feature)),
            "",
        )
        require(
            re.search(r"\bfalse\b", line) is not None,
            f"a project override changed Codex feature {feature}",
        )


def check_opencode(configuration):
    debug = run_process(
        [configuration["commands"]["opencode"], "debug", "config"],
        configuration,
        extra_environment={
            "OPENCODE_DISABLE_AUTOUPDATE": "true",
            "OPENCODE_DISABLE_MODELS_FETCH": "true",
        },
    )
    require(
        "/etc/opencode/opencode.json" in debug.stdout + debug.stderr,
        "opencode did not load its managed configuration",
    )


def check_jail(configuration):
    require(not os.access(configuration["personalFile"], os.W_OK), "the box can write the person's instructions")

    probe = Path(tempfile.mkdtemp(prefix=".agent-runtime-jail-", dir=configuration["workspace"]))
    script = r"""
set -eu
: > "$PROBE/workspace-write"
: > /tmp/agent-runtime-jail-write
rm -f /tmp/agent-runtime-jail-write
: > "$HOME/.claude/state-write"
rm -f "$HOME/.claude/state-write"
if ( : >> "$HOME/.agents/me.md" ) 2>/dev/null; then
  exit 41
fi
if ( : > "$HOME/outside-write" ) 2>/dev/null; then
  exit 42
fi
if ( : > /etc/agent-runtime-jail-write ) 2>/dev/null; then
  exit 43
fi
test -r /etc/claude-code/managed-settings.json
"""
    try:
        run_process(
            [
                configuration["commands"]["python"],
                configuration["jail"],
                "--config",
                configuration["path"],
                "--",
                "/bin/sh",
                "-c",
                script,
            ],
            configuration,
            cwd=probe,
            extra_environment={"PROBE": str(probe)},
        )
    finally:
        shutil.rmtree(probe, ignore_errors=True)


def normalized(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (dict, list)):
        return json.dumps(value, separators=(",", ":"), sort_keys=True)
    return str(value)


def check_memory(configuration):
    expected_hook_environment = {
        "CLAUDE_MEM_DISABLE_OBSERVATION": "1",
        "CLAUDE_MEM_TELEMETRY": "0",
        "DO_NOT_TRACK": "1",
    }
    environment_failures = []
    for key, expected in expected_hook_environment.items():
        actual = os.environ.get(key)
        if actual != expected:
            environment_failures.append(
                f"{key} must be {expected}, not {actual!r}"
            )
    if "CLAUDE_MEM_DISABLE_SUMMARY" in os.environ:
        environment_failures.append(
            "CLAUDE_MEM_DISABLE_SUMMARY must be unset so the reply-end summary stays enabled"
        )
    require(
        not environment_failures,
        "claude-mem hook environment: " + "; ".join(environment_failures),
    )

    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    base = configuration["memoryWorkerUrl"].rstrip("/")
    try:
        with opener.open(base + "/api/health", timeout=10):
            pass
        with opener.open(base + "/api/settings", timeout=10) as response:
            actual = json.load(response)
    except (OSError, ValueError) as error:
        raise CheckError(f"cannot read claude-mem's effective settings: {error}") from error
    failures = []
    for key, expected in configuration["memoryExpected"].items():
        # Hook switches live in the agent process environment, not the worker's settings endpoint.
        if key == "CLAUDE_MEM_DISABLE_OBSERVATION":
            continue
        if key not in actual:
            failures.append(f"{key} is absent")
        elif normalized(actual[key]) != normalized(expected):
            failures.append(f"{key} differs from its managed value")
    require(not failures, "claude-mem settings: " + "; ".join(failures))
    run_process(["agent-memory-check"], configuration, timeout=180)


def state_of(configuration):
    """What the checks depend on: changes whenever a program, a setting or the jail does."""
    digest = hashlib.sha256(configuration["path"].encode())
    for managed in MANAGED_FILES:
        digest.update(Path(managed).read_bytes())
    return digest.hexdigest()


def check(configuration, if_changed):
    stamp = Path(configuration["home"]) / ".cache" / "agent-runtime" / "checked"
    state = state_of(configuration)
    if if_changed and stamp.is_file() and stamp.read_text(encoding="utf-8") == state:
        print("agent-runtime: nothing changed since the last check passed", flush=True)
        return
    checks = (
        ("managed settings", check_managed_files),
        ("Claude Code", check_claude),
        ("Codex", check_codex),
        ("opencode", check_opencode),
        ("opencode's jail", check_jail),
        ("session memory", check_memory),
    )
    for name, function in checks:
        function(configuration)
        print(f"agent-runtime: {name} passed", flush=True)
    stamp.parent.mkdir(parents=True, exist_ok=True)
    stamp.write_text(state, encoding="utf-8")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True)
    parser.add_argument("command", choices=("check", "install"))
    parser.add_argument("--if-changed", action="store_true")
    arguments = parser.parse_args()
    configuration = read_json(arguments.config)
    configuration["path"] = arguments.config
    if arguments.command == "install":
        install(configuration)
        print("agent-runtime: agent state installed")
    else:
        check(configuration, arguments.if_changed)
        print("agent-runtime: all checks passed")


if __name__ == "__main__":
    try:
        main()
    except (CheckError, KeyError, OSError, ValueError) as error:
        print(f"agent-runtime: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
