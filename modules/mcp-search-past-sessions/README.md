# Session memory

`mcp-search-past-sessions` lets Claude Code, Codex and opencode search notes from earlier sessions. A box's database is shared by all three agents. Search happens only when an agent asks: starting a session, sending a prompt and reading a file inject no notes, summaries or instructions.

Each agent starts its own MCP child over standard input and output. The search server listens on no network port and has no accounts or keys of its own. Its memory tools call the worker over loopback HTTP. As packaged and configured here, the search process makes no external requests: telemetry and self-updates are disabled, and searching requires no model call.

The MCP process never starts the worker. The devbox configuration owns the worker, the hooks that take notes after tool calls, and the note-taker's credentials.

## Note-taking

The worker, not the MCP search process, calls the note-taker. `homelab.memory.noteTakerEnvironment` selects claude-mem's OpenAI-compatible provider and takes the endpoint and model from `fleet.inference.main`. The endpoint is a base URL such as one ending in `/v1`, not the full chat-completions path; claude-mem appends `/chat/completions` when it is absent.

It names the model `main-model-helper`, so the notes use [the helpers' places](../vllm-main-model/README.md#who-gets-a-place) and never an agent's.

The devbox configuration applies these values to the worker and supplies `CLAUDE_MEM_OPENAI_COMPAT_API_KEY` from its own secret. Neither the endpoint environment nor the credential belongs to the MCP search children. The worker reads its environment when it starts, so a changed endpoint, model, priority or credential takes effect at its next restart.

## State

`homelab.memory.dataDir` selects the data directory, and `homelab.memory.databaseFile` is its `claude-mem.db`. The default directory is `~/.claude-mem`. claude-mem expands `~/` against each launching process's `HOME`, so the default is a separate store for each agent user rather than an inherently box-wide path.

The live memory store consists of:

- `claude-mem.db`;
- `claude-mem.db-wal` and `claude-mem.db-shm`, SQLite's write-ahead-log sidecars.

The directory can also contain settings, telemetry consent, logs, worker marker files and optional snapshots under `backups/auto/`; those are not the note database. The worker creates the data directory with owner-only permissions.

Starting the worker creates a missing directory, database and schema. Starting only `claude-mem mcp` does not, because worker autostart is disabled. For an otherwise unmanaged installation, `claude-mem start` performs the initialization; a devbox uses its own worker management instead.

## Restore or empty the store

The notes are not backed up. Losing a box loses them. Restore by starting with no database and letting the worker create an empty one; new notes accumulate as the agents work. There is nothing to import.

To deliberately empty an existing store:

1. Close the agent sessions so their MCP child processes exit.
2. Stop the worker. Use `claude-mem stop` for a manually started worker, or the devbox's worker management.
3. Remove `claude-mem.db`, `claude-mem.db-wal` and `claude-mem.db-shm` from the effective data directory.
4. If snapshots were ever enabled, remove `backups/auto/` as well when the reset must discard every retained note.
5. Start the worker. It recreates the empty database and schema without another initialization step.

## Upgrades and upkeep

The worker applies schema migrations automatically when it opens the database after a package upgrade. An older binary refuses a newer schema rather than downgrading it. A rollback that crosses such a migration therefore needs either a package that understands the database or an empty reset; there is no backed-up older copy to restore.

No recurring pruning, compaction or integrity check is required. Use `claude-mem doctor` to diagnose the installation. Upstream's `prune` and `cleanup` commands are not note-database maintenance; a store that has grown too large can be emptied by the procedure above.
