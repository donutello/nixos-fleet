# Agent rules

This module holds the rules every agent on a box follows, whatever it works on: `general.md` on how to work, and `box.md` on
the box itself. It imports `devbox`, whose `project` command builds each workspace's `AGENTS.md` from them.

## What an agent reads

`project refresh [path]` rebuilds the `AGENTS.md` of the workspace around `path`, the current folder by default. Entering a
workspace does the same through its `.envrc`. The file holds, in this order:

1. The header below.
2. `general.md`, `box.md`, and what other modules add to `homelab.devbox.rules`: rules that hold in every project.
3. The rules of each tool server the project has on: the `rules` of its `homelab.mcp` entry, beside the server's code.
4. The person's `.agents/me.md`.
5. The workspace's `.agents/workspace.md`.
6. One line for each workspace inside this one.
7. Each repository's own `AGENTS.md`, then the titles of its decision records, from the list in its `docs/README.md`.

A rule that is about one tool belongs with that tool, so a project that doesn't use it doesn't carry it.

The header, with the three fields filled in from the box's settings:

```text
# Assembled workspace instructions

This read-only file is rebuilt by `project refresh`; do not edit it. A lesson belongs in a repo's `AGENTS.md` only
when it would make sense to a stranger's clone on another machine. A lesson about this box, workspace or workflow
belongs in `.agents/workspace.md`. A lesson about {person} in every project is requested with
`approval-request {host} {meVerb} '<line>'`; agents never edit `.agents/me.md`.
`devbox-me-replace-{person} '<old line>' '<new line>'` and `devbox-me-remove-{person} '<line>'` change and drop one.
Each editable instruction file ends with its `## Learnings` list. Add one concrete line and say where it went.
```

`{person}` is the devbox user, `{host}` is the container's host name, and `{meVerb}` is `devbox-me-append-` followed by
that user.

Generation writes `AGENTS.md` with mode `0444`. Unchanged content still has that mode reasserted. Changed content is
written to a temporary file in the same directory, made read-only, fsynced and atomically moved over the old file, so
regeneration does not leave an intermediate writable `AGENTS.md`.

## Nested workspaces and repositories

Only immediate subdirectories are considered. A directory is a child workspace when either:

- `.agents/workspace.md` is a file; or
- `.envrc` is a file and `nix/flake.nix` is a file.

Child workspaces are sorted by name. Each gets one line under `## Workspaces`, of this form, where `{child}` is the
directory name:

```text
- `{child}/`: read `{child}/AGENTS.md` before working there.
```

Creating a child workspace also refreshes its parent. The workspace check requires every child to have its own assembled
`AGENTS.md`.

Repository fragments follow the workspaces block. Repositories are immediate subdirectories other than child workspaces
that contain `.git` or `AGENTS.md`; they are sorted by name. Thus a workspace containing workspaces does not also treat
those children as repositories.

## Checking a workspace

Run:

```sh
project-check [path]
```

The optional path defaults to `.` and is resolved to its enclosing workspace. The command writes each mismatch to
standard error, prefixed by the workspace root, and exits non-zero. With no mismatches it prints:

```text
<workspace-root>: project layout and generated files match
```

It reports:

- an invalid workspace location;
- missing `.agents/mcp.json`, `.agents/workspace.md`, `.envrc`, `nix/flake.nix`, `.agents/skills`, `tickets/done` or
  `worktrees`, and an `.envrc` that does not load `./nix` and refresh the project;
- incorrect `.agents/me.md` or `.claude/skills` links, missing or stale skill links, and a stray `CLAUDE.md`;
- `me.md` or `workspace.md` without a final `## Learnings` list;
- a missing, stale or writable generated `AGENTS.md`;
- stale generated MCP client files;
- incorrect worktree settings;
- a child workspace without an assembled `AGENTS.md`;
- a repository directory with an invalid lowercase dashed name, no `AGENTS.md`, no `## Learnings` list or a `CLAUDE.md`;
- box or workspace files inside a repository: `.agents/mcp.json`, `.codex`, `.envrc`, `.mcp.json`, `opencode.json` or
  `opencode.jsonc`.

For generated instructions, the specific mismatches are `missing assembled AGENTS.md`, `AGENTS.md is stale; run project
refresh` and `AGENTS.md must be read-only`.

`project-check` only reports. It never repairs or regenerates anything; run `project refresh` separately to rebuild the
generated files.
