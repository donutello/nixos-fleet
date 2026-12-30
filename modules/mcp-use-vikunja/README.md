# Vikunja MCP

This module gives an agent access to its user's Vikunja plans as that user's bot user. The official MCP server is part of Vikunja itself (`pkg/modules/mcp` in `go-vikunja/vikunja`), available since Vikunja 2.7.0. It serves streamable HTTP at the server's `/api/v2/mcp` endpoint; there is no separate MCP binary to package.

The registry entry uses nixpkgs' `mcp-proxy` to present that endpoint as the stdio command `mcp-use-vikunja`. It starts no network listener. Both the bridge and Vikunja move with the fleet's nixpkgs lock.

## Fleet configuration

Import this module on each box whose users need it and set its full MCP endpoint on that host:

- Option: `homelab.vikunja.mcpEndpoint`
- Value: the Vikunja public URL with `/api/v2/mcp` appended

This is the complete endpoint, not the server's base URL and not an `/api/v1` address. No credential is set in Nix.

The module registers `use-vikunja` with `enabledByDefault = false`.

## Create the bot credential

Each person performs these steps in their own Vikunja account. This works with password login disabled: the person uses their normal single-sign-on session, while the bot itself never signs in interactively.

1. Open **Settings → Bot Users** and create a bot. Its username must start with `bot-`.
2. Give the bot access only to the Vikunja projects its person's agents may work on.
3. Create a token for that bot. Start with the **Typed tools read + write** preset, not **Full access**.
4. Keep **MCP → Access** selected. Retain read/write permissions only for projects, tasks, labels, assignees and comments. Remove user search and every other permission.

   The corresponding API permission groups are `projects`, `tasks`, `labels`, `tasks_assignees` and `tasks_comments`, plus the required `mcp:access` permission. Credentials, account changes, webhooks, shares, file transfer and administration are not exposed through Vikunja's MCP server.
5. Choose a custom expiry date ten years from the creation date, create the token and copy it.
6. On that person's box, as the user who runs the agents, create the token file. The following commands read the token without echoing it or putting it in shell history:

   ```sh
   install -m 700 -d "$HOME/.config/mcp-use-vikunja"
   bash <<'EOF'
   umask 077
   read -rsp "Vikunja bot token: " token
   printf '\n'
   printf '%s\n' "$token" > "$HOME/.config/mcp-use-vikunja/token"
   EOF
   ```

The file contains only the token and a trailing newline. It stays on that person's box: do not put it in either
repository, an age secret, generated client configuration or an agent bundle. Unless `API_ACCESS_TOKEN` is already set,
the wrapper reads it whenever an agent starts the server, so replacing it requires no rebuild.

## Switch it on for a project

Only a repository whose `AGENTS.md` links a Vikunja project should use this server. In that repository's `.agents/mcp.json`, switch on the registry entry named `use-vikunja`. Other projects leave it off.

Start a new agent session after changing the project selection or replacing the token. The agent then acts as the bot, within both the token's route permissions and the bot user's project access.

## Revoke, rotate and restore

To rotate a token, create its replacement for the same bot with the same restricted permissions, overwrite the token file using the procedure above, and then revoke the old token in Vikunja's bot token settings. New agent processes use the replacement immediately.

To revoke access without a replacement, revoke the bot's token in Vikunja and remove `$HOME/.config/mcp-use-vikunja/token` from the box.

This module keeps no other state. The token is reissuable rather than backed up; after losing it or rebuilding a box, issue a new restricted token. Vikunja's own database and attachments are state of the Vikunja service module, not of this MCP client.

The MCP module dispatches tool calls inside Vikunja and adds no telemetry or update check. The stdio bridge contacts the configured Vikunja endpoint when an agent uses the server.
