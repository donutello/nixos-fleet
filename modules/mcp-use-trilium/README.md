# Trilium MCP server

`mcp-use-trilium` gives agents access to the notebook belonging to their box's person. It bridges the registry's stdio transport to the notebook's built-in Streamable HTTP MCP endpoint. Agents can search, read, create, edit, move and label notes.

The registry entry is installed only in boxes whose person has a notebook in `fleet.notebooks.people`. It is off by default and is selected separately by each project.

## Make a credential

Enable the built-in server only when the person wants their agents to use the notebook:

1. Open the notebook's **Options → AI / LLM** and switch on **MCP server**. Its endpoint is the notebook origin followed by `/mcp`.
2. Open **Options → ETAPI**, choose **Create new ETAPI token**, and give it a name that identifies the box.
3. Copy the token when it is displayed. Trilium stores only its hash, so the value cannot be retrieved later.
4. On that person's box, as that person, store it as one line in the runtime credential file:

   ```sh
   install -d -m 700 "$HOME/.config/trilium-mcp"
   read -r -s -p 'ETAPI token: ' token; printf '\n'
   install -m 600 /dev/null "$HOME/.config/trilium-mcp/etapi-token"
   printf '%s\n' "$token" > "$HOME/.config/trilium-mcp/etapi-token"
   unset token
   ```

An ETAPI token grants full read and write access to the notebook and has no permission scopes or expiry. Keep it out of shell history, `.agents/mcp.json`, project files, the Nix configuration and registry environment values. It must remain only in the credential file on that person's box.

The MCP endpoint authenticates the token itself; the web proxy adds no separate authentication requirement. The MCP path makes no telemetry or update requests.

## Select it for a project

Set the registry entry to `true` in the project's `.agents/mcp.json`:

```json
{
  "servers": {
    "use-trilium": true
  }
}
```

Run `project refresh` to regenerate the agents' configurations. This adds Trilium to the project's selection; servers enabled by default remain enabled unless the file explicitly switches them off.

To stop using it in that project, set the entry to `false` and run `project refresh` again. If no project needs notebook access, revoke the token and switch off **MCP server** in the notebook.

## Revoke and rotate

- **Revoke:** open **Options → ETAPI** and delete the token. This immediately removes the access granted to that credential.
- **Rotate:** create a replacement token, write it to the same credential file using the commands above, and verify that an agent can search and read notes. Then delete the old token under **Options → ETAPI**.
- **Lost box:** revoke its token before issuing a credential for a replacement box.

## State and restore

This module keeps no service state and starts no network listener. The credential file is not backed up; restore access by issuing a new token as above.

The notebook database holds the MCP enablement setting and hashed token records. Backing up and restoring that database belongs to the notebook service, not to this module.
