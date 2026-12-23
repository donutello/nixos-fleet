#!/usr/bin/env python3
import argparse
import json
import os
from pathlib import Path
import sys


class JailError(Exception):
    pass


def secure_directory(value):
    path = Path(value)
    if not path.is_absolute():
        raise JailError(f"not an absolute directory: {path}")
    try:
        path.mkdir(parents=True, exist_ok=True, mode=0o700)
        resolved = path.resolve(strict=True)
    except OSError as error:
        raise JailError(f"cannot prepare {path}: {error}") from error
    if path.is_symlink() or resolved != path:
        raise JailError(f"writable jail paths may not contain symlinks: {path}")
    if not path.is_dir():
        raise JailError(f"not a directory: {path}")
    return path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--agent", choices=("claude", "codex", "opencode"), required=True)
    parser.add_argument("--config", required=True)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    arguments = parser.parse_args()

    configuration = json.loads(Path(arguments.config).read_text(encoding="utf-8"))
    command = arguments.command
    if command and command[0] == "--":
        command = command[1:]
    if not command or not Path(command[0]).is_absolute():
        raise JailError("the jailed command must have an absolute executable path")

    workspace_root = secure_directory(configuration["workspace"])
    worktrees = secure_directory(configuration["worktrees"])
    starting_directory = Path.cwd().resolve(strict=True)
    # t3code also starts agents in folders of its own, to ask for their version or a title. Those get no folder to write.
    inside = any(
        starting_directory.is_relative_to(folder) for folder in (workspace_root, worktrees)
    )
    writable_workspace = starting_directory if inside else None
    if arguments.agent == "opencode":
        # One opencode server multiplexes session directories, so its process jail covers the
        # workspace root. Managed opencode permissions remain the per-session folder boundary.
        writable_workspace = workspace_root

    state_paths = [secure_directory(path) for path in configuration["statePaths"]]
    temporary = secure_directory("/tmp")
    bwrap = [
        configuration["bubblewrap"],
        "--unshare-user",
        "--unshare-uts",
        "--unshare-ipc",
        "--die-with-parent",
        "--new-session",
        "--ro-bind",
        "/",
        "/",
        "--dev",
        "/dev",
        # A box is a container itself, where the kernel refuses a fresh /proc; its own one stays visible. It is
        # writable because an agent's own sandbox, started inside this one, sets its user mapping there.
        "--bind",
        "/proc",
        "/proc",
        "--bind",
        str(temporary),
        str(temporary),
    ]
    if writable_workspace is not None:
        bwrap.extend(["--bind", str(writable_workspace), str(writable_workspace)])
    for node in sorted(Path("/dev").glob("nvidia*")):
        bwrap.extend(["--dev-bind", str(node), str(node)])
    for state in state_paths:
        bwrap.extend(["--bind", str(state), str(state)])
    bwrap.extend(["--chdir", str(starting_directory), "--"])

    environment = dict(os.environ)
    environment["CLAUDE_CONFIG_DIR"] = str(Path(configuration["home"]) / ".claude")
    environment["HOME"] = configuration["home"]
    environment["TMPDIR"] = str(temporary)
    if arguments.agent == "opencode":
        environment["OPENCODE_DISABLE_AUTOUPDATE"] = "true"
        environment["OPENCODE_DISABLE_MODELS_FETCH"] = "true"

    os.execvpe(bwrap[0], [*bwrap, *command], environment)


if __name__ == "__main__":
    try:
        main()
    except (JailError, OSError, ValueError) as error:
        print(f"session-jail: {error}", file=sys.stderr)
        sys.exit(1)
