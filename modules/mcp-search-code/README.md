# code-memory

`search-code` keeps a graph of a codebase's symbols, calls and routes between agent sessions. It is off by default:
projects that do not need the graph save about 4,000 tokens of tool context per request.

## Enable it for a project

Select the entry named `search-code` in the project's `.agents/mcp.json`, then start a new agent session. The box
translates that selection for Claude Code, Codex and opencode. This is a project-file change, not a system
configuration change.

## Index

Each agent user has separate indexes under `~/.cache/codebase-memory-mcp/`. A project's graph is
`<project>.db`, with `<project>.db-wal` and `<project>.db-shm` while SQLite uses them. `CBM_CACHE_DIR` can relocate
the base directory; this module sets no override.

The project name and root come from the canonical absolute path given to the indexer. Clones and linked worktrees at
different paths therefore have separate indexes. An agent session's own project is rooted at the client's working
directory.

Build the first index with the MCP tool `index_repository`, passing the checkout's absolute path. Automatic indexing
of new projects at session start is off.

While a project is the root of an open session, the background watcher refreshes a Git project's index after HEAD
moves or the worktree reaches a new dirty state. This covers commits, checkouts and pulls in a watched project.
`index_status` reports whether a project is watched and, if not, why.

An index created from the CLI, or from a session rooted elsewhere, is not watched. Non-Git roots are not watched
either. Run `index_repository` again after changes in those cases. A worktree at a new path must also be indexed as
its own project.

## Restore

Indexes are not backed up: they can be built again from the repository. The server has no accounts, tokens or keys
to issue, revoke or rotate.

To discard a damaged or stale index and rebuild it from the current checkout:

1. Call `delete_project` for the project; `list_projects` lists the indexed project names. This removes its database
   and SQLite sidecars and unregisters it from the watcher.
2. Call `index_repository` with the current checkout's absolute path.

Other agents' servers do not have to be stopped. `delete_project` takes the shared per-project lock and refuses while
an index operation is active; retry after that operation finishes. Use the tool rather than removing the files by
hand, which would bypass that lock.
