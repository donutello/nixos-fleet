#!/usr/bin/env python3
import argparse
import concurrent.futures
import fcntl
import json
import os
import pwd
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

# Seconds an agent waits for one tool call: a queued picture or a deep search takes far longer than the agents' own limits.
MCP_TIMEOUT = 3600
ENVRC = "use flake ./nix\nproject refresh\n"
MCP_SELECTION = '{\n  "servers": {}\n}\n'
WORKSPACE_RULES = "# Workspace\n\n## Learnings\n"


class ProjectError(Exception):
    pass


def json_text(value):
    return json.dumps(value, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


def read_json(path):
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, ValueError) as error:
        raise ProjectError(f"cannot read {path}: {error}") from error
    if not isinstance(value, dict):
        raise ProjectError(f"{path} must contain a JSON object")
    return value


def write_text(path, content, mode=0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        if path.read_text(encoding="utf-8") == content:
            path.chmod(mode)
            return
    except (FileNotFoundError, IsADirectoryError, UnicodeError):
        pass
    descriptor, temporary = tempfile.mkstemp(dir=path.parent, prefix=".project-")
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
            os.fchmod(stream.fileno(), mode)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def ensure_symlink(path, target):
    if os.path.lexists(path):
        if not path.is_symlink():
            raise ProjectError(f"{path} exists and is not the required symlink")
        if os.readlink(path) == target:
            return
        path.unlink()
    path.parent.mkdir(parents=True, exist_ok=True)
    os.symlink(target, path)


def personal_file(configuration):
    return Path(configuration["personalFile"])


def is_workspace(path):
    return (
        (path / ".agents" / "workspace.md").is_file()
        or (path / ".envrc").is_file()
        and (path / "nix" / "flake.nix").is_file()
    )


def find_workspace(start):
    path = Path(start).resolve()
    if path.is_file():
        path = path.parent
    for candidate in (path, *path.parents):
        if is_workspace(candidate):
            return candidate
    raise ProjectError(f"no workspace found from {start}")


def child_workspaces(root):
    return sorted(
        (
            child
            for child in root.iterdir()
            if child.is_dir() and child != root and is_workspace(child)
        ),
        key=lambda path: path.name,
    )


def repositories(root):
    inners = set(child_workspaces(root))
    return sorted(
        (
            child
            for child in root.iterdir()
            if child.is_dir()
            and child not in inners
            and ((child / ".git").exists() or (child / "AGENTS.md").exists())
        ),
        key=lambda path: path.name,
    )


def validate_name(name):
    if (
        not name
        or name in {".", ".."}
        or "/" in name
        or "\\" in name
        or any(ord(character) < 32 or ord(character) == 127 for character in name)
    ):
        raise ProjectError(f"invalid file or directory name: {name!r}")


def validate_slug(name, kind):
    if re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", name) is None:
        raise ProjectError(
            f"{kind} {name!r} must use lowercase letters, digits and single dashes"
        )


def validate_workspace_location(root, configuration):
    workspace_root = Path(configuration["workspace"]).resolve()
    try:
        relative = root.relative_to(workspace_root)
    except ValueError as error:
        raise ProjectError(f"workspaces belong under {workspace_root}") from error

    depth = len(relative.parts)
    if depth == 3 and not is_workspace(root.parent):
        raise ProjectError("a nested workspace must be inside a workspace of workspaces")
    if depth not in (2, 3):
        raise ProjectError(
            "a workspace is an area's project, or a course inside a workspace of workspaces"
        )
    for component in relative.parts:
        validate_slug(component, "workspace folder")


def install_skills(root, configuration):
    skills_directory = root / ".agents" / "skills"
    skills_directory.mkdir(parents=True, exist_ok=True)
    desired = configuration["skills"]
    for name in desired:
        validate_name(name)
    for child in skills_directory.iterdir():
        if child.is_symlink() and child.name not in desired:
            child.unlink()
    for name, target in sorted(desired.items()):
        ensure_symlink(skills_directory / name, target)
    ensure_symlink(root / ".claude" / "skills", "../.agents/skills")


def refresh_layout(root, configuration):
    (root / ".agents").mkdir(parents=True, exist_ok=True)
    ensure_symlink(root / ".agents" / "me.md", str(personal_file(configuration)))
    (root / "tickets" / "done").mkdir(parents=True, exist_ok=True)
    (root / "worktrees").mkdir(exist_ok=True)
    install_skills(root, configuration)


def refresh_worktrees(root, configuration):
    for repository in repositories(root):
        if not (repository / ".git").exists():
            continue
        subprocess.run(
            [
                configuration["git"],
                "-C",
                str(repository),
                "config",
                "worktree.useRelativePaths",
                "true",
            ],
            check=True,
        )
        # Repair also converts administrative links written before the setting changed.
        subprocess.run(
            [configuration["git"], "-C", str(repository), "worktree", "repair"],
            check=True,
        )


def worktree_errors(root, configuration):
    errors = []
    for repository in repositories(root):
        if not (repository / ".git").exists():
            continue
        result = subprocess.run(
            [
                configuration["git"],
                "-C",
                str(repository),
                "config",
                "--get",
                "worktree.useRelativePaths",
            ],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0 or result.stdout.strip() != "true":
            errors.append(
                f"{repository} must set worktree.useRelativePaths=true; run project refresh"
            )
    return errors


def server_registry(configuration):
    registry = {}
    for name, server in configuration["servers"].items():
        validate_name(name)
        command = server.get("command")
        arguments = server.get("args")
        environment = server.get("environment", {})
        enabled = server.get("enabledByDefault")
        if not isinstance(command, str) or not command:
            raise ProjectError(f"MCP server {name} has no command")
        if not isinstance(arguments, list) or not all(
            isinstance(argument, str) for argument in arguments
        ):
            raise ProjectError(f"MCP server {name} has invalid arguments")
        if not isinstance(environment, dict) or not all(
            isinstance(key, str) and isinstance(value, str)
            for key, value in environment.items()
        ):
            raise ProjectError(f"MCP server {name} has an invalid environment")
        if not isinstance(enabled, bool):
            raise ProjectError(f"MCP server {name} has an invalid default state")
        registry[name] = {
            "args": arguments,
            "command": command,
            "enabled": enabled,
            "environment": environment,
        }
    return registry


def selection(root, configuration):
    path = root / ".agents" / "mcp.json"
    data = read_json(path)
    if set(data) != {"servers"} or not isinstance(data["servers"], dict):
        raise ProjectError(f"{path} must have only a servers object")
    servers = server_registry(configuration)
    states = {name: server["enabled"] for name, server in servers.items()}
    for name, enabled in data["servers"].items():
        if name not in servers:
            raise ProjectError(f"{path} names unknown MCP server {name}")
        if not isinstance(enabled, bool):
            raise ProjectError(f"MCP selection for {name} must be true or false")
        states[name] = enabled
    return servers, states


def toml_string(value):
    return json.dumps(value, ensure_ascii=False)


def mcp_outputs(root, configuration):
    servers, states = selection(root, configuration)
    claude = {}
    opencode = {}
    codex_lines = [
        "# Generated from .agents/mcp.json; edit that file and run project refresh.",
        "",
    ]
    for name in sorted(servers):
        server = servers[name]
        enabled = states[name]
        if enabled:
            entry = {
                "args": server["args"],
                "command": server["command"],
                "type": "stdio",
            }
            if server["environment"]:
                entry["env"] = server["environment"]
            claude[name] = entry
        local = {
            "command": [server["command"], *server["args"]],
            "disabled": not enabled,
            "timeout": {"execution": MCP_TIMEOUT * 1000},
            "type": "local",
        }
        if server["environment"]:
            local["environment"] = server["environment"]
        opencode[name] = local

        codex_lines.extend(
            [
                f"[mcp_servers.{toml_string(name)}]",
                f"command = {toml_string(server['command'])}",
                f"args = {json_text(server['args']).strip()}",
                f"enabled = {str(enabled).lower()}",
                f"tool_timeout_sec = {MCP_TIMEOUT}",
            ]
        )
        if server["environment"]:
            variables = ", ".join(
                f"{toml_string(key)} = {toml_string(value)}"
                for key, value in sorted(server["environment"].items())
            )
            codex_lines.append(f"env = {{ {variables} }}")
        codex_lines.append("")
    return {
        root / ".mcp.json": json_text({"mcpServers": claude}),
        root / ".codex" / "config.toml": "\n".join(codex_lines).rstrip() + "\n",
        root / "opencode.json": json_text({"mcp": {"servers": opencode}}),
    }


def refresh_mcp(root, configuration):
    for path, content in mcp_outputs(root, configuration).items():
        write_text(path, content)


def trust_in_codex(root):
    """Codex silently leaves out the tool servers of a workspace it hasn't been told to trust, and takes no parent folder."""
    path = Path.home() / ".codex" / "config.toml"
    path.parent.mkdir(mode=0o700, exist_ok=True)
    with path.open("a+", encoding="utf-8") as stream:
        # Two refreshes at once would both add the table, and Codex refuses a file that has one twice.
        fcntl.flock(stream, fcntl.LOCK_EX)
        stream.seek(0)
        text = stream.read()
        try:
            known = tomllib.loads(text).get("projects", {})
        except tomllib.TOMLDecodeError:
            return
        if str(root) not in known:
            table = f"[projects.{toml_string(str(root))}]\ntrust_level = \"trusted\"\n"
            stream.write(("\n" if text.endswith("\n") else "\n\n") + table if text else table)


def decisions(repository):
    """The titles of a repository's decision records, from the list its docs/README.md keeps."""
    index = repository / "docs" / "README.md"
    if not index.is_file():
        return
    titles = re.findall(
        r"^- \[(ADR-\d+)\]\(([^)]+)\): (.+)$", index.read_text(encoding="utf-8"), re.MULTILINE
    )
    if titles:
        yield (
            f"## Decisions in `{repository.name}/`\n\nEach title is a rule. Before you change what one covers, read its "
            f"record in `{repository.name}/docs/`.\n\n"
            + "\n".join(f"- {number} (`{path}`): {title}" for number, path, title in titles)
        )


def assembled_agents(root, configuration):
    me_path = root / ".agents" / "me.md"
    workspace_path = root / ".agents" / "workspace.md"
    general = Path(configuration["general"]).read_text(encoding="utf-8").strip()
    personal = me_path.read_text(encoding="utf-8").strip()
    workspace = workspace_path.read_text(encoding="utf-8").strip()
    header = f"""# Assembled workspace instructions

This read-only file is rebuilt by `project refresh`; do not edit it. A lesson belongs in a repo's `AGENTS.md` only
when it would make sense to a stranger's clone on another machine. A lesson about this box, workspace or workflow
belongs in `.agents/workspace.md`. A lesson about {configuration['person']} in every project is requested with
`approval-request {configuration['host']} {configuration['meVerb']} '<line>'`; agents never edit `.agents/me.md`.
`devbox-me-replace-{configuration['person']} '<old line>' '<new line>'` and `devbox-me-remove-{configuration['person']} '<line>'` change and drop one.
Each editable instruction file ends with its `## Learnings` list. Add one concrete line and say where it went."""
    servers, states = selection(root, configuration)
    parts = [header, general]
    parts.extend(
        Path(configuration["servers"][name]["rules"]).read_text(encoding="utf-8").strip()
        for name in sorted(servers)
        if states[name] and configuration["servers"][name].get("rules")
    )
    parts.append(personal)
    parts.append(workspace)

    inners = child_workspaces(root)
    if inners:
        lines = ["## Workspaces", ""]
        lines.extend(
            f"- `{inner.name}/`: read `{inner.name}/AGENTS.md` before working there."
            for inner in inners
        )
        parts.append("\n".join(lines))
    for repository in repositories(root):
        own = repository / "AGENTS.md"
        if not own.is_file():  # somebody else's repository, cloned here
            continue
        instructions = own.read_text(encoding="utf-8").strip()
        parts.append(
            "\n\n".join(
                [f"# Repository `{repository.name}/`", instructions, *decisions(repository)]
            )
        )
    return "\n\n---\n\n".join(parts) + "\n"


def refresh_agents(root, configuration):
    write_text(root / "AGENTS.md", assembled_agents(root, configuration), 0o444)


def refresh(root, configuration):
    refresh_layout(root, configuration)
    refresh_mcp(root, configuration)
    trust_in_codex(root)
    refresh_worktrees(root, configuration)
    refresh_agents(root, configuration)


def refresh_all(configuration):
    """For an agent that starts outside every workspace and is told its folder only later."""
    top = Path(configuration["workspace"])
    roots = [root for depth in ("*/*", "*/*/*") for root in top.glob(depth) if (root / ".agents" / "workspace.md").is_file()]

    def one(root):
        try:
            refresh(root, configuration)
        except (OSError, ProjectError, subprocess.CalledProcessError) as error:
            print(f"project: {root}: {error}", file=sys.stderr)

    with concurrent.futures.ThreadPoolExecutor() as pool:
        list(pool.map(one, roots))


def has_learnings(path):
    try:
        headings = [
            line.strip()
            for line in path.read_text(encoding="utf-8").splitlines()
            if line.startswith("## ")
        ]
    except (OSError, UnicodeError):
        return False
    return bool(headings) and headings[-1] == "## Learnings"


def check(root, configuration):
    errors = []

    def require(condition, message):
        if not condition:
            errors.append(message)

    def require_link(path, target):
        require(
            path.is_symlink() and os.readlink(path) == target,
            f"{path} must link to {target}",
        )

    try:
        validate_workspace_location(root, configuration)
    except ProjectError as error:
        errors.append(str(error))

    for relative in (
        ".agents/mcp.json",
        ".agents/workspace.md",
        ".envrc",
        "nix/flake.nix",
    ):
        require((root / relative).is_file(), f"missing {relative}")
    for relative in (".agents/skills", "tickets/done", "worktrees"):
        require((root / relative).is_dir(), f"missing directory {relative}")
    # The workspace's own variables and keys may follow these two lines.
    require(
        (root / ".envrc").is_file()
        and (root / ".envrc").read_text(encoding="utf-8").startswith(ENVRC),
        ".envrc must start by loading ./nix and refreshing the project",
    )
    require_link(root / ".agents" / "me.md", str(personal_file(configuration)))
    require_link(root / ".claude" / "skills", "../.agents/skills")
    require(not (root / "CLAUDE.md").exists(), "CLAUDE.md would hide AGENTS.md")

    for name, target in sorted(configuration["skills"].items()):
        require_link(root / ".agents" / "skills" / name, target)
    if (root / ".agents" / "skills").is_dir():
        for child in (root / ".agents" / "skills").iterdir():
            if child.is_symlink():
                require(
                    child.name in configuration["skills"],
                    f"stale skill link {child}",
                )

    for path in (
        personal_file(configuration),
        root / ".agents" / "workspace.md",
    ):
        require(has_learnings(path), f"{path} must end with a ## Learnings list")

    try:
        expected_agents = assembled_agents(root, configuration)
        agents = root / "AGENTS.md"
        require(agents.is_file(), "missing assembled AGENTS.md")
        if agents.is_file():
            require(
                agents.read_text(encoding="utf-8") == expected_agents,
                "AGENTS.md is stale; run project refresh",
            )
            require(
                stat.S_IMODE(agents.stat().st_mode) & 0o222 == 0,
                "AGENTS.md must be read-only",
            )
    except (OSError, UnicodeError, ProjectError) as error:
        errors.append(f"cannot assemble AGENTS.md: {error}")

    try:
        for path, expected in mcp_outputs(root, configuration).items():
            require(path.is_file(), f"missing generated MCP configuration {path}")
            if path.is_file():
                require(
                    path.read_text(encoding="utf-8") == expected,
                    f"{path} is stale; run project refresh",
                )
    except ProjectError as error:
        errors.append(str(error))

    errors.extend(worktree_errors(root, configuration))

    for inner in child_workspaces(root):
        require(
            (inner / "AGENTS.md").is_file(),
            f"inner workspace {inner.name} has no assembled AGENTS.md",
        )
    forbidden = (
        ".agents/mcp.json",
        ".codex",
        ".envrc",
        ".mcp.json",
        "opencode.json",
        "opencode.jsonc",
    )
    for repository in repositories(root):
        try:
            validate_slug(repository.name, "repository folder")
        except ProjectError as error:
            errors.append(str(error))
        instructions = repository / "AGENTS.md"
        require(instructions.is_file(), f"{repository} has no AGENTS.md")
        require(
            has_learnings(instructions),
            f"{instructions} must end with a ## Learnings list",
        )
        require(
            not (repository / "CLAUDE.md").exists(),
            f"{repository}/CLAUDE.md would hide AGENTS.md",
        )
        for relative in forbidden:
            require(
                not (repository / relative).exists(),
                f"{repository}/{relative} is box or workspace configuration, not repo content",
            )
    return errors


def copy_template(source, target):
    shutil.copytree(source, target, dirs_exist_ok=True, symlinks=True)
    for path in (target, *target.rglob("*")):
        if not path.is_symlink():
            path.chmod(path.stat().st_mode | 0o200)


def create_workspace(root, repository_name, template, configuration):
    validate_workspace_location(root, configuration)
    if root.exists() and any(root.iterdir()):
        raise ProjectError(f"{root} is not empty")
    if template not in configuration["templates"]:
        raise ProjectError(f"no template {template}; there are {', '.join(sorted(configuration['templates']))}")
    folders = configuration["templates"][template]
    if repository_name is not None:
        validate_slug(repository_name, "repository folder")
    copy_template(folders["workspace"], root)
    if repository_name is not None:
        repository = root / repository_name
        copy_template(folders["repository"], repository)
        rules = repository / "AGENTS.md"
        write_text(rules, re.sub(r"\A# .*", f"# {repository_name}", rules.read_text(encoding="utf-8")))
        subprocess.run(
            [configuration["git"], "init", "--quiet", str(repository)],
            check=True,
        )
    refresh(root, configuration)
    if is_workspace(root.parent):
        refresh(root.parent, configuration)


def open_workspace(root):
    """Allows its environment and lists it in T3 Code. The workspace is made by now, so neither failing undoes that."""
    for command in (["direnv", "allow", str(root)], ["t3", "project", "add", str(root), "--title", root.name]):
        try:
            subprocess.run(command, check=True)
        except (OSError, subprocess.CalledProcessError) as error:
            print(f"project: '{' '.join(command)}' failed, run it yourself: {error}", file=sys.stderr)


def convert(root, configuration):
    """Keeps what a person wrote: the workspace's old AGENTS.md becomes the part of it that is edited by hand."""
    rules = root / ".agents" / "workspace.md"
    if rules.exists():
        raise ProjectError(f"{root} already has this layout")
    old = root / "AGENTS.md"
    text = old.read_text(encoding="utf-8").rstrip() + "\n" if old.is_file() else WORKSPACE_RULES
    if "\n## Learnings\n" not in text:
        text += "\n## Learnings\n"
    write_text(rules, text)
    if not (root / ".agents" / "mcp.json").exists():
        write_text(root / ".agents" / "mcp.json", MCP_SELECTION)
    for replaced in (root / ".agents" / "skills", root / ".claude" / "skills", root / ".mcp.json", root / "opencode.json"):
        if replaced.is_dir() and not replaced.is_symlink() and replaced.parent.name == ".claude":
            for skill in replaced.iterdir():
                shutil.move(skill, root / ".agents" / "skills" / skill.name)
            replaced.rmdir()
        elif replaced.is_file():
            shutil.copy2(replaced, replaced.with_name(replaced.name + ".before"))
    refresh(root, configuration)
    print(f"Converted {root}. Its old AGENTS.md is .agents/workspace.md now: take out what the general rules say already.")


def printable(line):
    if not line.strip() or any(ord(character) < 32 or ord(character) == 127 for character in line):
        raise ProjectError("the approved line must be one nonempty printable line")
    return line.strip()


def personal_text(path, owner):
    """The person's file, or only its heading while there is none. It runs as root, so no link is followed."""
    try:
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            descriptor = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=directory)
            with os.fdopen(descriptor, encoding="utf-8") as file:
                return file.read()
        finally:
            os.close(directory)
    except FileNotFoundError:
        return f"# Personal instructions for {owner}\n\n## Learnings\n"


def write_personal(path, text):
    """The directory is root's, and the box sees it read-only: only approved commands on the host get here."""
    partial = path.with_name(f".{path.name}.{os.getpid()}")
    descriptor = os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
    with os.fdopen(descriptor, "w", encoding="utf-8") as file:
        os.fchmod(file.fileno(), 0o644)
        file.write(text)
        file.flush()
        os.fsync(file.fileno())
    partial.replace(path)


def seed_me(path, owner, old):
    """Moves over what the person had in their home, once."""
    path = Path(path)
    if not path.exists():
        write_personal(path, personal_text(Path(old), owner))


def append_me(path, owner, line):
    line = printable(line)
    text = personal_text(Path(path), owner)
    write_personal(Path(path), text.removesuffix("\n") + f"\n{line}\n")


def change_me(path, owner, old, new):
    """Replaces the one line that reads `old` with `new`, or removes it when `new` is None."""
    old = printable(old)
    lines = personal_text(Path(path), owner).splitlines()
    found = [number for number, line in enumerate(lines) if line.strip() == old]
    if len(found) != 1 or old.startswith("#"):
        raise ProjectError(f"{len(found)} lines read that way; name exactly one line that is not a heading")
    lines[found[0] : found[0] + 1] = [] if new is None else [printable(new)]
    write_personal(Path(path), "\n".join(lines) + "\n")


def load_configuration(path):
    if path is None:
        raise ProjectError("this command needs --config")
    configuration = read_json(Path(path))
    required = {
        "general",
        "git",
        "home",
        "host",
        "meVerb",
        "person",
        "personalFile",
        "servers",
        "skills",
        "templates",
        "workspace",
    }
    if not required.issubset(configuration):
        raise ProjectError("the project configuration is incomplete")
    return configuration


def main():
    parser = argparse.ArgumentParser(prog="project")
    parser.add_argument("--config")
    commands = parser.add_subparsers(dest="command", required=True)

    create = commands.add_parser("create")
    create.add_argument("--workspaces", action="store_true")
    create.add_argument("--template", default="project")
    create.add_argument("workspace")
    create.add_argument("repository", nargs="?")

    for name in ("check", "refresh"):
        command = commands.add_parser(name)
        command.add_argument("path", nargs="?", default=".")
        if name == "refresh":
            command.add_argument("--auto", action="store_true")
            command.add_argument("--all", action="store_true", help="every workspace; one that fails is reported and left")

    convert_command = commands.add_parser("convert", help="give a workspace from before this layout its files")
    convert_command.add_argument("path", nargs="?", default=".")

    for name, arguments in (
        ("seed-me", ("old",)),
        ("append-me", ("line",)),
        ("replace-me", ("old", "new")),
        ("remove-me", ("old",)),
    ):
        command = commands.add_parser(name)
        for argument in ("path", "owner", *arguments):
            command.add_argument(argument)

    args = parser.parse_args()
    if args.command == "seed-me":
        seed_me(args.path, args.owner, args.old)
        return 0
    if args.command == "append-me":
        append_me(args.path, args.owner, args.line)
        return 0
    if args.command in ("replace-me", "remove-me"):
        change_me(args.path, args.owner, args.old, getattr(args, "new", None))
        return 0

    configuration = load_configuration(args.config)
    if args.command == "create":
        if args.workspaces == (args.repository is not None):
            raise ProjectError("give a repository name, or use --workspaces without one")
        # personal/name is a workspace of the box's, wherever it is typed.
        root = (Path(configuration["workspace"]) / args.workspace).resolve()
        create_workspace(root, args.repository, args.template, configuration)
        open_workspace(root)
        print(f"Created {root}")
        return 0

    if args.command == "refresh" and args.all:
        refresh_all(configuration)
        return 0

    try:
        root = find_workspace(args.path)
    except ProjectError:
        if args.command == "refresh" and args.auto:
            return 0
        raise
    if args.command == "refresh" and args.auto and not (root / ".agents" / "workspace.md").is_file():
        return 0  # a workspace from before this layout: only its person converts it, with `project convert`
    if args.command == "convert":
        convert(root, configuration)
        return 0
    if args.command == "refresh":
        refresh(root, configuration)
        return 0

    errors = check(root, configuration)
    for error in errors:
        print(f"{root}: {error}", file=sys.stderr)
    if errors:
        return 1
    print(f"{root}: project layout and generated files match")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ProjectError, subprocess.CalledProcessError) as error:
        print(f"project: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
