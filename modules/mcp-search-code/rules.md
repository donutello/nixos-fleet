# Code memory

Use `search-code` for a project's code shape: symbols, definitions, calls and routes. It complements session memory,
which records what earlier sessions did rather than how the code is connected. The server is available only when the
project enables `search-code` in `.agents/mcp.json`; refresh the project and start a new session after changing that
selection.

## Index the checkout

Automatic indexing at session start is off. Call `index_repository` with the checkout's canonical absolute path, then
use the indexed project name returned by `list_projects` as the required `project` argument of the graph tools.

Indexes are path-specific. Index each clone and linked worktree separately, including a worktree created for one
ticket.

Use `index_status` to check whether the project is watched:

- A Git project that is the root of an open session is refreshed after HEAD moves or the worktree reaches a new dirty
  state.
- An index created from another session root or from the CLI, and an index of a non-Git root, is not watched. Call
  `index_repository` again after changes before relying on that graph.

For a damaged or untrustworthy index, call `delete_project`, then rebuild with `index_repository`. Do not remove the
SQLite files by hand. The index is derived from the checkout and needs no backup.

## Find and read code

Start with the graph instead of scanning whole files:

1. Use `search_graph` to find symbols and definitions. Use a BM25 `query`, regex `name_pattern` or `qn_pattern`, and
   narrow the result with filters such as `label` or `file_pattern`. Results carry the qualified name, file and lines.
2. Use `get_code_snippet` with the symbol's `qualified_name` to read its exact source. Use `get_file_outline` when the
   declarations of one known file are the useful view.
3. Page through structural and semantic results independently where applicable. Do not treat the first page as the
   whole result.

## Trace calls and impact

Use `trace_path` with `function_name` and `project`:

- `direction: "inbound"` finds callers, `"outbound"` finds callees, and the default `"both"` finds both.
- Increase `depth` when the immediate neighbours do not answer the impact question.
- Tests are excluded by default; set `include_tests: true` when assessing what a change can break.
- Follow `next_cursor` with the traversal arguments unchanged before concluding that the trace is complete.

Use `detect_changes` to map a Git diff to affected files and impact. Its inbound direction shows callers; outbound
shows dependencies.

## Inspect routes and architecture

Routes are `Route` nodes, not a separate tool:

- Use `search_graph` with `label: "Route"` to find them.
- Use `get_architecture` with `aspects: ["routes"]` for the bounded route view.
- Use `trace_path` in `topology` mode to walk routes, controllers and infrastructure, or `cross_service` mode for
  service edges.

For multi-hop or aggregate questions, use read-only `query_graph` Cypher. Call `get_graph_schema` with
`diagnostics: "full"` first when the available labels, edges or properties are unclear.

## Verify the graph

Graph results are leads, not proof. `check_index_coverage` can expose coverage and freshness gaps, but a clean result
does not prove completeness, and an empty result does not prove that no caller or route exists. Confirm consequential
answers against the current source and run the project's checks before calling the work done.

Before a structural change, read the repository's ADRs listed in `docs/README.md` and stored in `docs/decisions/`. If
the change requires a decision record, use the `record-decision` skill and the repository's own rules. Never use `manage_adr` or
the code graph to store decisions.
