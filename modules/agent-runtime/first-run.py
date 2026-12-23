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


def install(configuration):
    for value in configuration["statePaths"]:
        Path(value).mkdir(parents=True, exist_ok=True, mode=0o700)
    personal = Path(configuration["personalFile"])
    personal.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if not personal.exists():
        personal.write_text(
            "# Personal instructions\n\n## Learnings\n", encoding="utf-8"
        )

    # A home from before CLAUDE_CONFIG_DIR was set has this file, with the login's account, beside the folder.
    previous = Path(configuration["home"]) / ".claude.json"
    current = Path(configuration["home"]) / ".claude" / ".claude.json"
    if previous.is_file() and not current.exists():
        shutil.copy2(previous, current)


def check_managed_files(configuration):
    claude = read_json("/etc/claude-code/managed-settings.json")
    require(claude.get("autoMemoryEnabled") is False, "Claude private memory is enabled")
    require(claude["env"].get("CLAUDE_CODE_DISABLE_AUTO_MEMORY") == "1", "Claude memory override is absent")
    require(claude["permissions"].get("deny") == ["Agent", "Task"], "Claude subagents are not denied")
    require(
        claude["permissions"].get("disableBypassPermissionsMode") == "disable",
        "Claude bypassPermissions is not disabled",
    )
    require(claude["sandbox"].get("enabled") is True, "Claude's sandbox is disabled")
    require(
        claude["sandbox"].get("allowUnsandboxedCommands") is False,
        "Claude permits unsandboxed commands",
    )
    require(
        claude["sandbox"].get("failIfUnavailable") is True,
        "Claude does not fail when its sandbox is unavailable",
    )
    require(
        claude["sandbox"].get("enableWeakerNestedSandbox") is True,
        "Claude's sandbox isn't set up for a container, so its commands would not start",
    )
    require(
        configuration["personalFile"] in claude["sandbox"]["filesystem"].get("denyWrite", []),
        "Claude does not deny writes to me.md",
    )

    with open("/etc/codex/requirements.toml", "rb") as stream:
        codex = tomllib.load(stream)
    require(codex.get("sandbox_mode") == "workspace-write", "Codex is not pinned to workspace-write")
    require(codex.get("approval_policy") == "never", "Codex approval requests are not pinned off")
    require(codex.get("allowed_sandbox_modes") == ["read-only", "workspace-write"], "Codex allows a full-access sandbox")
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


def check_jails(configuration):
    # From a session only its own folder can be written, from a terminal the whole workspace.
    here = Path.cwd().resolve()
    workspace = Path(configuration["workspace"])
    probe = Path(
        tempfile.mkdtemp(
            prefix=".agent-runtime-jail-", dir=here if here.is_relative_to(workspace) else workspace
        )
    )
    script = r"""
set -eu
: > "$PROBE/workspace-write"
: > /tmp/agent-runtime-jail-write
rm -f /tmp/agent-runtime-jail-write
: > "$HOME/.claude/state-write"
rm -f "$HOME/.claude/state-write"
if ( : > "$HOME/.agents/me.md" ) 2>/dev/null; then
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
        for agent in ("claude", "codex", "opencode"):
            run_process(
                [
                    configuration["commands"]["python"],
                    configuration["jail"],
                    "--config",
                    configuration["path"],
                    "--agent",
                    agent,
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
        ("managed restrictions", check_managed_files),
        ("Claude Code", check_claude),
        ("Codex", check_codex),
        ("opencode", check_opencode),
        ("session jails", check_jails),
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
