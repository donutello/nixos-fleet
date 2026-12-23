# MCP servers

`homelab.mcp` is the fleet's registry of agent tool servers. It provides their commands and client-neutral startup metadata; it keeps no state itself.

## Add a server

Declare one `homelab.mcp.<name>` entry in that server's own `modules/mcp-<name>/default.nix`. Set `command` to the executable and its arguments, `enabledByDefault` to the default project selection, and `environment` to any variables needed only by that server process. Name it for what it does, as the skills are named: `search-web`, `make-pictures`.

A server that asks a model reads the caller's own gateway token from the file named in `GATEWAY_TOKEN_FILE`. `homelab.mcpTokenFile` sets it for every server at once; on a box, `boxq` does. The file is read at each call, so a rotated token needs no restart.

Importing the module installs the generated `mcp-<name>` command. There is no central server list or per-agent command list to edit. The server speaks MCP v2 over standard input and output; `nix flake check` verifies its start-up handshake.

## Select servers for a project

A project switches registry entries on or off by name in its `.agents/mcp.json`. Entries with `enabledByDefault = true` are selected unless the project switches them off; the other entries are selected only where a project switches them on.

The box translates that one file into the configurations used by Claude Code, Codex and opencode. Keep the project selection in `.agents/mcp.json` rather than maintaining separate agent-specific server lists.

## Tell agents how to use it

What an agent must know beyond the tools' own descriptions goes into a `rules.md` beside the server, named in its entry's
`rules`. It joins the instructions of each project that has the server on, and of no other.

## Processes, state and files

A server listens on no network port. Each agent starts its own copy as a child process under the agent's own user and communicates with it over the child's standard input and output. A helper that remains running listens on a socket in a directory that only that user can open. Anything a server stores is readable only by the user it runs as.

Files a server writes stay inside the project and never overwrite an existing file.

The registry itself keeps no state, so it needs no backup or restore procedure.
