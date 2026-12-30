# Nextcloud MCP

This module adds two MCP registry entries to every devbox on a host that imports it. Both run as the box's person, speak MCP over standard input and output, and listen on no network port. Neither is selected by default.

- `use-nextcloud` enables files over WebDAV, calendar and Collectives. Its tools act with that person's Nextcloud permissions, so files, events and pages show that person as their actor.
- `use-nextcloud-calendar` enables only the calendar operations needed to plan study sessions: list calendars, list events, list upcoming events, find free time, and create, change or delete an event.

The server contacts only the fleet's Nextcloud service. Its stdio mode has no telemetry, update check, metrics listener, tracing setup or semantic-search downloader.

## Create the credential

Nextcloud app passwords are separate from the account's sign-in password and can be revoked individually.

1. Sign in to Nextcloud as the same person whose box will run the server.
2. Open the avatar menu, then **Personal settings → Security → Devices & sessions**.
3. Create a new device-specific password for `nextcloud-mcp`. Copy it immediately: Nextcloud shows the plain password only once.
4. Give it to the box in one of the two ways below.

As a fleet secret, which survives a new box: `<host>/nextcloud-app-password-<person>.age` in the fleet's secrets, readable by that host and the administrators. Paste the password into `agenix -e` and deploy. The box gets it read-only, and the next restart of the box picks it up.

Or by hand, for that box alone. On it, store the password without putting it in shell history:

   ```sh
   install -d -m 700 ~/.config/nextcloud-mcp
   install -m 600 /dev/null ~/.config/nextcloud-mcp/app-password
   read -r -s -p 'Nextcloud app password: ' password; printf '\n'
   printf %s "$password" > ~/.config/nextcloud-mcp/app-password
   unset password
   ```

Keep the file owned by that person and readable only by them. It is never part of a project bundle. A fleet secret wins over the file in the home. Each agent starts the server as that person, and the wrapper reads the file at startup.

If an SSO-only account cannot complete a request for a local account password during app-password creation, stop rather than entering an SSO password into another prompt. That account's ability to issue app passwords must be established first.

## Select it for a project

Edit the workspace's `.agents/mcp.json`, run `project refresh`, and start a new agent session. Command-line arguments and credentials cannot be supplied through this file.

For files, calendar and Collectives:

```json
{
  "servers": {
    "use-nextcloud": true
  }
}
```

For the restricted calendar set, select only the second entry:

```json
{
  "servers": {
    "use-nextcloud": false,
    "use-nextcloud-calendar": true
  }
}
```

Do not select both entries in one project: that would start two servers with overlapping calendar tools.

## Rotate, revoke and remove access

To rotate a credential, create another app password, replace the contents of the secret (then deploy) or of `app-password` using the same file permissions, and start new agent sessions. Revoke the old device entry in **Devices & sessions** once the new credential is in use.

Where there is no secret, removing the local file stops new server processes but does not revoke an already issued
password. To withdraw access, revoke its device or session in the same Nextcloud list. To remove local access as well,
delete the file:

```sh
rm ~/.config/nextcloud-mcp/app-password
```

A fleet secret is withdrawn by removing its `.age` file and its line in `secrets.nix`.

The server keeps no state of its own, so there is nothing local to back up or restore. The credential file can be recreated from a newly issued app password. Nextcloud content remains Nextcloud's own state and follows that service's backup procedure.
