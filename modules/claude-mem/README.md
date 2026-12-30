# Session memory

claude-mem is the box's record of what its agents did in earlier sessions. It records without anyone maintaining notes,
uses the fleet's own model endpoint for note-taking, and gives all three agents one database per box. It complements
the other homes for knowledge rather than copying them:

- settled decisions, facts and project instructions belong in the project's repositories;
- claude-mem holds what was asked, investigated, learned, completed and what comes next;
- a summary is not a verbatim transcript or a complete list of files touched, so work that needs the person's exact
  words must read the retained session logs;
- memory is searched only when an agent explicitly needs earlier work. Nothing of it is inserted into session starts,
  prompts, instructions or file reads.

Each box has an independent worker and store. Agents on another box can neither search nor receive its notes.

## What is recorded

The intended record is one summary when an agent finishes a reply, not an observation and model call after every tool
call. The current agent already knows its own session; the summary exists for a later one. `CLAUDE_MEM_DISABLE_SUMMARY`
is deliberately left unset so the reply-end summary remains enabled.

At the packaged revision, the agents do not all honour that contract:

| Agent | What its hooks persist |
|---|---|
| Claude Code and Codex | The session row and prompt text, followed by one reply-end summary. With observation disabled, their hooks write no observation or raw tool-use records. |
| opencode | Its plugin ignores the observation and summary switches. It still posts observations and tool activity, and summarizes when the session becomes idle. |

Consequently, the shared database can contain opencode observations even though per-tool recording is disabled for the
other agents. Those records are not the normal search workflow below.

## State and backup

The store is `$HOME/.claude-mem` for the box's owner.

| Path | Role |
|---|---|
| `claude-mem.db` | The canonical SQLite store: sessions, prompts, summaries, any observations or tool uses, and the FTS5 keyword indexes. |
| `claude-mem.db-wal`, `claude-mem.db-shm` | SQLite's live write-ahead-log sidecars. They belong with the database while the worker runs. |
| `chroma/`, `chroma-sync-state.json` | The semantic-search index and its synchronisation state. Both are derived from the database and rebuilt by worker startup. |
| `settings.json` | Locally created configuration. It can contain credentials and is not a regenerable cache, although the module does not put the gateway token there. |
| `.env` | Another possible location for locally configured credentials. The module likewise does not put the gateway token there. |
| `backups/` | Optional same-box database snapshots under `auto/`, together with restore metadata. Automatic snapshots are off by default, and these files are not an independent backup. |
| `corpora/` | Derived corpus indexes. |
| `logs/` | Worker logs, which are disposable but can retain session text. |
| `observer-sessions/`, `combined_certs.pem` | Local observer and worker support state, not the canonical note store. |
| `worker.pid`, `worker-heartbeat.json`, `.worker-clean-shutdown`, `.server-beta.runtime.json`, `supervisor.json`, `transcript-watch.json`, `transcript-watch-state.json` | Runtime or opt-in watcher state. |

This module configures no backup of the store. Resetting or losing it loses the recorded notes unless a fleet has added
its own backup. A new worker creates an empty schema; it does not replay retained agent transcripts. Transcript and
memory-file watchers are opt-in and are not enabled here. Project knowledge must therefore survive in the project's
repositories, not only in session memory.

Deleting the database does not recreate deleted notes by rebuilding an index. Conversely, rebuilding the semantic
index from a retained database does not require any agent history to be replayed.

## Searching explicitly

The `memory` MCP server is enabled by default and runs `claude-mem mcp` as the agent's child. Both it and:

```sh
claude-mem search "<query>"
```

use the box's already running worker, database and indexes. Neither receives the note-taker's gateway credential, and
neither starts another worker.

Keep the returned context small:

1. Start with `search`. Its principal arguments are `query`, `limit`, `project`, `platformSource`, `type`, `obs_type`,
   `dateStart`, `dateEnd`, `offset` and `orderBy`. `limit` defaults to 20 and is capped at 100. Read the matching
   summaries or sessions before fetching anything larger.
2. Use `timeline` for chronological context around a selected result. Supply an observation ID as `anchor`, or a
   `query` from which to find one. `depth_before` and `depth_after` default to 5, are capped at 20, and can be narrowed
   with `project`.
3. Fetch detail only for IDs actually found. `get_observations` and the exceptional raw-payload lookup
   `get_tool_uses` accept at most 100 required IDs per call. They return nothing for Claude Code and Codex sessions
   whose observation capture was disabled; they are not the way to retrieve those agents' summaries. They can still
   return rows written by opencode or another source.

`dumb_search` remains a shallow one-call lookup by title-word overlap. Other observation, work-state, team, corpus and
review tools can remain registered even where the managed configuration disables the features that would feed them.
Registration alone does not mean that useful records exist. This revision has no `delete_memory` MCP tool; the reset
procedure below is the supported local operation.

An empty database and a query without matches are successful searches: the CLI prints `No matching memories found.`
and exits zero. A dead worker instead reports that the worker is not running and exits nonzero. Search and
`claude-mem doctor` are read-only clients of the running worker.

## Managed settings and outbound requests

The managed environment, rather than hand edits to `settings.json`, determines behaviour:

| Purpose | Managed configuration |
|---|---|
| Reply summaries without Claude Code or Codex tool observations | `CLAUDE_MEM_DISABLE_OBSERVATION=1`; `CLAUDE_MEM_DISABLE_SUMMARY` is removed if otherwise supplied. |
| No automatic memory context | `CLAUDE_MEM_CONTEXT_OBSERVATIONS=0`, `CLAUDE_MEM_CONTEXT_SESSION_COUNT=0`, `CLAUDE_MEM_CONTEXT_SHOW_LAST_SUMMARY=false`, `CLAUDE_MEM_MEMORY_SEARCH_HOOK_ENABLED=false`, `CLAUDE_MEM_WORK_STATE_ENABLED=false`, `CLAUDE_MEM_MEMORY_INSTRUCTIONS_ENABLED=false`. |
| No file context or generated instruction files | `CLAUDE_MEM_DISABLE_FILE_CONTEXT=1`; folder-generated `CLAUDE.md` support remains off. |
| One module-managed worker | `CLAUDE_MEM_DATA_DIR` selects the box store for search children, and `CLAUDE_MEM_WORKER_AUTOSTART=false` prevents them from starting a competing worker. |
| Note-taking below interactive agent work | `CLAUDE_MEM_PROVIDER=openai-compatible`; the base URL comes from the fleet's main inference description, and the model name `main-model-helper` gives the notes [the helpers' places](../vllm-main-model/README.md#who-gets-a-place). |
| No usage reporting | `CLAUDE_MEM_TELEMETRY=0` and `DO_NOT_TRACK=1` independently disable claude-mem's reporting; the latter also covers other programs that honour it. |
| No independent updates | The CLI wrapper sets `CLAUDE_MEM_AUTO_UPDATE=false`. An externally managed worker also stands down the updater instead of fighting the service manager. Claude Code's managed settings turn off its own background update of the plugin (`extraKnownMarketplaces.thedotmack.autoUpdate`). |
| No hosted memory service | Cloud Sync's token, user and hub settings remain empty, so it is inactive. CMEM Pro is unused. |

Ordinary keyword and semantic searches are local. The expected external request is the note-taker call to the
configured inference endpoint. There is one additional installation-time dependency: semantic search starts a pinned
`chroma-mcp` through `uv`, which can fetch that package and its dependencies from PyPI when the local cache does not
already contain them. Whether its embedding model weights are bundled or downloaded separately is not established, so
a first semantic-index start with an empty cache must not be assumed to work offline.

## Verification

At the start of the first session on a box, after a memory-configuration change, and after a reset or index rebuild,
run:

```sh
agent-memory-check
```

The check:

- waits for the managed worker's readiness endpoint;
- compares the note-taker settings the worker exposes with their expected values;
- runs `claude-mem doctor`;
- performs a real search, for which no matches is a valid result; and
- reads the current gateway token and makes a small live request through the configured note-taker endpoint, using
  the managed model and helper priority.

Every part must pass before memory is described as working. An unavailable endpoint or an inactive replacement
credential fails the live check without damaging the local store. Report a failed check rather than treating its
printed progress as success.

## Endpoint credential and rotation

The note-taker uses the person's existing `llm-<person>` bearer token for the AI gateways, not a memory-only token.
The host exposes it read-only inside the box at:

```text
/run/agent-memory/gateway-token
```

Only the worker and `agent-memory-check` are given it, and agent sessions and MCP search children get no gateway API key
from it. The file is mounted into the box and belongs to its person, though, so a session running as them could read it.
Never copy it into `settings.json`, `.env`, shell startup files, project configuration, logs or command output.

There is one current token per person. Each gateway's `ai-gateway-auth.service` snapshots and reads its tokens at
process start. The memory worker likewise reads its copy at process start; only the check re-reads the file on every
run.

Agenix replacement alone does not update the running box's view. Its bind mount still refers to the old secret
generation, so restarting only `agent-memory-worker.service` is insufficient. The whole box must restart, through its
restart button or an admin's container restart, to re-resolve the mount.

Rotate the shared token as a coordinated interruption:

1. Generate an independent replacement and update its encrypted file. Deploy it to every gateway host and the box's
   host. Already running authenticators and the running box continue using their old copies.
2. Restart the whole box so its worker receives the replacement, then immediately restart `ai-gateway-auth.service`
   on every gateway that accepts the token. The gateway restarts activate the replacement and revoke the old token.
   Between the box and gateway restarts, note-taker requests can fail because the two sides temporarily hold different
   tokens.
3. Update and, where required, restart every other client of the person's shared token.
4. Run `agent-memory-check` in the box. Its live request verifies the replacement after the authenticators have
   restarted.

For urgent revocation, deploy the replacement and restart the gateway authenticators first, accepting the interruption,
then restore the box and other clients. No ordering provides seamless rotation while each side holds only one token
and reads it at process start.

## Resetting notes

A full reset permanently discards the box's searchable notes. It does not touch project repositories or agent session
histories.

1. Close all agent sessions on the box so their MCP child processes exit.
2. Have an admin stop `agent-memory-worker.service`. The box owner has no usable sudo access for controlling the unit.
   Do not substitute `claude-mem stop` for managing this systemd-managed worker.
3. As the box's owner, remove the canonical database, its sidecars and every derived or snapshot copy of the notes:

   ```sh
   DATA_DIR="$HOME/.claude-mem"
   rm -f -- \
     "$DATA_DIR/claude-mem.db" \
     "$DATA_DIR/claude-mem.db-wal" \
     "$DATA_DIR/claude-mem.db-shm" \
     "$DATA_DIR/chroma-sync-state.json"
   rm -rf -- \
     "$DATA_DIR/chroma" \
     "$DATA_DIR/backups"
   ```

   Removing `backups/` is necessary even if snapshots were enabled only previously; otherwise old notes survive there.
   If the purpose is erasure of retained session text rather than merely emptying memory search, also remove `logs/`
   and the derived `corpora/`.
4. Have the admin start `agent-memory-worker.service`. Its dependency runs `agent-memory-install.service` first, so do
   not run the installer separately. A whole-box restart through the owner's button or an admin is the alternative
   lifecycle operation and starts the same units in the same order.
5. Run `agent-memory-check`. Its search may report no matches and still pass.

The next worker start recreates an empty database and semantic index. It does not replay retained agent transcripts.
Do not remove `settings.json`, `.env` or the installed agent hook and plugin files merely to reset notes; none depends
on the database, and every worker start re-runs the installer in any case.

## Rebuilding only the search indexes

The FTS5 keyword indexes live inside `claude-mem.db`. There is no separate keyword-index file to remove, and keeping
the database keeps those indexes.

To rebuild only the semantic index, close agent sessions and have an admin stop the worker as above. Then, as the box's
owner:

```sh
DATA_DIR="$HOME/.claude-mem"
rm -rf -- "$DATA_DIR/chroma"
rm -f -- "$DATA_DIR/chroma-sync-state.json"
```

Start the worker again. Startup automatically backfills the semantic index from the retained database; a missing or
discarded collection is likewise recreated. The installer needs no separate run because it precedes every worker
start. Finish with `agent-memory-check`.
