# Agent runtime

This module gives each devbox the same three agents, managed settings, session memory and locked t3code launchers. The
devbox README covers projects and ordinary box use; this README covers what the agents may do, verification and
recovery.

## What the agents may do

**Claude Code and Codex run unrestricted**, for every person with a box: no sandbox, no jail and no permission
questions, in t3code and in a terminal. They can do on the box whatever its person can, so whatever a session brings
into the box is in their hands too: tokens in the home folder, and an SSH agent forwarded by an editor or `ssh -A`. The
boundary is between the box and the servers (ADR-0023). Do not forward an SSH agent that opens a server's root account
to a box, unless the agents are meant to have it.

Their private memories stay off, by settings the box manages, and so do opencode's subagents.

Claude Code's subagents are off unless a person turns them on for their own box, with `claudeCodeSubagents = true;` in
their `fleet.people` entry. Codex's are on. Such a subagent waits for no place in the box's queue and uses up its
person's own plan, so the rules have agents hand work to `delegate` and use their own only when their person says so.
A project picks Claude's subagent model in its
`.claude/settings.json`: `CLAUDE_CODE_SUBAGENT_MODEL` and, to hold every subagent to it, `CLAUDE_CODE_SUBAGENT_MODEL_FORCE`.

`~/.agents/me.md` steers every agent in every project, so the box mounts it read-only and a change waits for its
person's approval.

**opencode stays inside its folder.** Its managed permissions and a bubblewrap jail around it both hold it there: the
system is read-only except for the workspace root, the box's `/tmp` and the programs' own state directories. The jail
limits **writes**, not reads or network connections. A box is a container, so the jail can't mount a `/proc` of its own
and the session sees the box's other processes.

opencode's own `websearch` is denied in a box: it asks which service to search with, and a run nobody watches ends
there. The `search-web` server is the way to search.

### Models in a box

opencode offers the fleet's main model as the `fleet` provider. A fleet adds a model on a machine that a box reaches
only through a SOCKS5 proxy with `homelab.remoteModels.<provider>` in a box module; `remote-models.nix` says what each
option is. The box listens on the loopback port and passes each connection through the proxy, so nothing new is routed.
The server's API key is a file the fleet puts in the box.

### opencode refuses instead of asking

opencode's managed permissions deny every file or command outside its session folder. The refusal is immediate: nobody
is asked for approval and no notification is sent. A job that genuinely needs wider access belongs to another agent,
not to an opencode override.

One opencode server can multiplex sessions rooted in different folders, so its outer jail covers the workspace root.
Its managed per-session permissions remain the folder boundary; the wider jail does not license it to write into a
neighbouring session.

## Told in every session

Box rules reach an agent through a workspace's `AGENTS.md`, which is rebuilt when a shell visits the workspace. What
must reach every new session goes in `homelab.devbox.systemInstructions` instead: Claude gets it as its managed memory
and Codex as its developer instructions. opencode doesn't get it; what it must know comes with its tools, and a tool
server marked `everywhere` is in its managed settings.

## A T3 session's folder

A T3 session has no login shell before it, so its wrapper does what one would: it refreshes the workspace and loads the
folder's direnv environment, and it sets `BASH_ENV` so that each of the agent's shells loads the environment of the
folder it runs in. Codex and opencode start in the home folder and are told their workspace later, so for them every
workspace is refreshed. The shells set `PROJECT_REFRESHED`, which makes the `project refresh` in `.envrc` do nothing:
it already ran, and would add a quarter of a second to every command. A blocked `.envrc` stays blocked; nothing here allows one.

## Handing work off

Use `delegate` for the one supported handoff path. A delegated task is a small, checkable piece of work, waits for box
capacity like any other session and returns its check command and output as evidence. A delegated task cannot delegate
again.

`delegate` is strongly advised. An agent uses its built-in subagents only when its person says so, whatever its harness
says about them. Do not add another handoff mechanism.

## Where a lesson belongs

When a correction is not already covered, add one concrete learning and say where it went:

| The lesson is about | Where it belongs |
|---|---|
| The repository, and would make sense to someone who cloned it elsewhere | That repository's `AGENTS.md` |
| This box, workspace or way of working here | The workspace's `.agents/workspace.md` |
| The person in every project | An approved addition to `~/.agents/me.md` |

Each instruction file ends with its `## Learnings` list. Do not keep private agent notes elsewhere, and do not create
`CLAUDE.md` or repository-local `.agents` instruction files. claude-mem is searchable session history, not an
instruction store.

Nothing in the box can write `me.md`. The server changes it after an approval; the commands are in the
[devbox approval procedure](../devbox/README.md#approvals). opencode cannot make that request, so it puts the proposed
line in its answer instead.

## Installation, updates and first-run checks

`agent-runtime-install.service` runs whenever the box starts, before agent sessions start. It creates missing state
directories and the `~/.agents/me.md` link, and copies a login file Claude Code left in the home folder to `~/.claude`, where
`CLAUDE_CONFIG_DIR` keeps it now. It also starts t3code's "Add project" folder browser in the workspace, unless a
folder has been chosen under Settings, Threads. No separate first-run installation command is needed.

A host configuration switch deliberately leaves a running box alone. New agents or managed settings take effect at the
box's next deliberate restart, using the ordinary [box restart procedure](../devbox/README.md#restart-a-box). Do not
restart a box merely because an update ran.

At the start of the first session on a box, and after any change to the agents, their managed settings or session memory,
run inside the box:

```sh
agent-runtime-check
```

The check fails rather than merely printing a warning. It verifies:

- the managed settings: unrestricted Claude Code and Codex, no private memories, Claude Code's subagents only
  for a person who turned them on;
- Claude Code's managed-settings source;
- Codex's enforcement against a deliberate project override;
- opencode's managed configuration;
- opencode's jail, including allowed writes and refused writes outside the workspace and to `me.md`; and
- claude-mem's health, effective settings, search path and a live note-taker request.

The final stage includes `agent-memory-check`. It needs the box's memory worker and the configured inference gateway
to be reachable. A failed live request does not damage the local note store.

After a memory reset or index rebuild, `agent-memory-check` is also the standalone verification command. Report any
failure; do not claim that the settings or memory work until the relevant check passes.

## Disconnects, restarts and resumption

| Event | What survives | How work resumes |
|---|---|---|
| A desktop, browser or phone disconnects | The agent processes and saved threads on the box | Reconnect the client. An existing pairing grant is enough; the running work does not stop. |
| t3code restarts | Saved threads, settings and pairings in the persistent home | Running turns, terminals and agent processes are interrupted. Open the saved thread and resume from it and the ticket notes. |
| The box restarts | The home, workspace, cold storage, saved threads and pairings | Running agents do not continue, and `/tmp` is empty. Resume from the saved thread and ticket notes rather than assuming an interrupted turn finished. |
| The box or its persistent state is lost | Only material held elsewhere, principally pushed repositories | Old threads, pairings and local agent histories do not return. Follow the recovery procedure below. |

If an old provider session cannot be reattached, t3code can continue a saved thread through a replacement provider
session reconstructed from stored context. That is not evidence that the interrupted command completed; inspect the
files, ticket notes and checks.

Queued ticket work keeps its durable recovery information in the workspace's tickets, branches and worktrees. An
interrupted queued session is resumed rather than started over, and a model reply that breaks off midway is retried
without charging the task. Read run progress from `agentq`, not from chat.

## Rebuild agent state after losing a box

Devboxes and their agent state are not backed up. There is no backup from which to restore a replacement box. Project
knowledge should be in pushed repositories; uncommitted or unpushed work, workspace-only tickets, old threads and
session notes are lost.

After an admin provides the replacement box:

1. **Retire the old credentials.** Revoke credentials held by the lost box and issue replacement forge and GitHub
   credentials where needed. Do not copy a fleet private key or approval token onto the box.
2. **Let the runtime install itself.** Start the box normally and log in with your own SSH key. The start runs the
   runtime installer and memory worker. Do not copy old agent state directories onto the replacement.
3. **Sign the agents in again.**
   - Claude Code keeps its ordinary Linux credentials and transcripts under `~/.claude`. Run `claude auth login`, or
     start `claude` and complete its first-launch login. Over SSH, copy the login URL into a browser and paste back any
     code it displays.
   - Codex keeps its configuration, credentials and session rollouts under `~/.codex`. Run `codex login`; on a headless
     box, use `codex login --device-auth`. `codex login status` shows the active authentication method.
   - opencode keeps its provider credentials, sessions, logs and service state under `~/.config/opencode`,
     `~/.local/share/opencode` and `~/.local/state/opencode`. Run `opencode auth login` for each external provider you
     use.
4. **Pair t3code devices again.** Old threads and pairing grants cannot be recovered. While the session server is
   running, create a fresh one-time link for each device:

   ```sh
   t3 pair
   ```

   Open the application link on a desktop, the direct pairing URL in a browser, or scan the QR code on a phone. A
   device's saved environment can be paired again with a fresh link. Treat pairing links and QR codes as passwords.
5. **Recreate workspaces and clones.** Create the workspaces you need, then clone each pushed repository from the forge
   or another copy, keeping the repository's remote name. For a workspace and its first repository, the project tool
   is:

   ```sh
   project create /workspace/AREA/PROJECT REPOSITORY
   cd /workspace/AREA/PROJECT
   direnv allow
   ```

   Let each flake supply its tools. After changing an environment, `direnv exec . COMMAND` runs a command through the
   new environment. Recreate Python environments with `uv venv` and install each project's declared dependencies with
   `uv`.

   Run `project refresh` to regenerate workspace files, then `project check`. The check only reports problems; it does
   not repair them. Edit source instruction files rather than the assembled, read-only `AGENTS.md`.
6. **Rebuild disposable memory and indexes.**
   - The memory worker creates a missing `~/.claude-mem` database and schema when it starts, and applies schema
     migrations itself. Later sessions create new notes and indexes; retained agent transcripts are not replayed into
     memory. If the worker is not running, have an admin start `agent-memory-worker.service`; that also runs its own
     memory installer, which must not be run separately.
   - code-memory indexes live under `~/.cache/codebase-memory-mcp/`. In each project that uses the server, call its MCP
     tool `index_repository` with the checkout's absolute path. To replace a damaged index, call `delete_project`
     first and then `index_repository`; do not remove its database files by hand.
   - The `search-web` server has no persistent extraction cache to rebuild. A replacement browser profile starts empty, so
     sign in to required sites and solve challenges again when asked.
   - `find-passages` keeps its embedding cache in the project's `.cache/mcp-find-passages`. A fresh search recreates it
     automatically. To reset a stale cache, delete that directory and run the search again; the source files remain
     authoritative.
7. **Verify the replacement.** Run `agent-runtime-check`. Until it passes, treat the runtime as unverified rather than
   working around a failed settings, jail or memory check.

The full replacement procedure, including sites, tunnels and other box state, is in
[Replace a box](../devbox/README.md#replace-a-box).
