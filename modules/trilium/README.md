# Trilium

Each entry in `fleet.notebooks.people` gets an independent TriliumNext server, system user, data directory and
loopback port on `fleet.notebooks.host`. Its public address is `https://notes-<person>.<domain>`. Trilium is
single-user: separate instances keep one person's notes and scripting away from everyone else's. Notes are edited
by their owner and shared outward only as read-only pages.

## Add a notebook and bind its sign-in

1. Add the person to `fleet.notebooks.people` and import this module on the notebook host. The sign-in module
   provisions the `trilium-<person>` client and its groups from the same list.
2. Add the person to Kanidm's `trilium-<person>-users` group. This group is the access gate; Trilium itself does
   not interpret Kanidm's user or administrator groups. Mint the client's basic secret as the
   [sign-in module's README](../kanidm/README.md) describes, and encrypt `shared/kanidm-trilium-<person>.age` to
   the sign-in host, the notebook host and every admin. The file contains the raw secret, with no variable name.
3. Open the notebook's address. During first-time setup, choose a long local password and keep it in the person's
   password manager. There is no username. This password remains necessary for application synchronization and
   password-based API token issuance.
4. Sign in with that password. Open **Options → Other → Network** and clear **Check for updates automatically**.
   This is a per-account database setting, not a server configuration setting; versions arrive with the fleet's
   lock instead of Trilium's GitHub check.
5. Open **Options → Password & Auth**, select **OpenID Connect provider** under **Sign-in with**, and use
   **Connect account**. Complete the Kanidm prompt as the notebook's owner, then return to Trilium.

Trilium enrolls the Kanidm account's subject identifier, not its username: there is no username-based account
creation or adoption. Only that enrolled identity can subsequently sign in. Once enrollment is complete, the web
password form is replaced by Kanidm's button; there is no local-password web fallback. Existing Trilium sessions
continue during a Kanidm outage, but new sign-ins cannot start.

To withdraw access, remove the person from `trilium-<person>-users` to prevent new Kanidm sign-ins. An already open
Trilium session lasts until its own expiry; stop `trilium-<person>.service` if access must end immediately. Do not
delete the instance or its data directory merely to remove an account.

## Applications and synchronization

The desktop application's self-hosted synchronization does not use Kanidm. On a new, uninitialized desktop, choose
synchronization from an existing server and enter:

- server address: `https://notes-<person>.<domain>`;
- password: the local Trilium password chosen during setup;
- a one-time code or recovery code as well, only if the person has enabled TOTP.

For an existing desktop, the same settings are under **Options → Sync**. Enabling Kanidm sign-in does not change
them. Upgrade the server and every synchronized desktop together when their sync protocol versions differ.

At the pinned server version, upstream does not document a native Android application that keeps a full offline
copy and synchronizes it. The mobile web interface can be installed as a web app and signs in through Kanidm after
binding, but it has no offline copy. Trilium Sender for Android uses the server address and local password to send
content; it is not a full notebook synchronization client. An iPhone likewise uses the web interface.

## Agents, MCP and API tokens

The built-in MCP server starts disabled. Leave it disabled until the person asks their agents to use the notebook.
To enable it, open **Options → AI / LLM**, switch on **MCP server**, and use the endpoint shown there:
`https://notes-<person>.<domain>/mcp`.

Create its credential under **Options → ETAPI**. Copy the token when it is shown and keep it only on that person's
own agent box, never in either repository or in a shared secret. Configure it as the MCP connection's Bearer token.
The same kind of token authenticates ETAPI without enabling MCP.

An ETAPI token has full access to the notebook, with no scopes or expiry. MCP can search, read, create, edit, move
and label notes; notes labelled `#excludeFromLlm` are hidden from it. Trilium does not ask for approval of an
external assistant's calls, so the agent's own permission settings remain important.

- **Revoke:** delete the token under **Options → ETAPI**.
- **Rotate:** create a replacement, update the agent box, verify it, then delete the old token.
- **Reset the local password:** while signed in, use **Options → Password → Change password**. Changing or resetting
  it logs out existing sessions.

## What belongs in a notebook

Trilium holds what its person wants to find and read again: lessons, personal how-tos, comparisons and ideas. An
agent saves material only when the person asks, in the form the person requests.

- Decisions and settled facts belong in the relevant repository.
- Plans and real-world tasks belong in the planner.
- Explanations for other people belong in the shared wiki.
- Agent session history remains in the agents' own memory system.

Do not import notes or archives from untrusted people. Keep backend scripting and the SQL console disabled unless
the owner has a specific need; imported and scripted content can execute with the server's privileges.

## State, backup and restore

`/var/lib/trilium-<person>` contains all server-side state:

- `document.db`, with its SQLite WAL and shared-memory siblings while running;
- `backup/`, including Trilium's automatic daily, weekly, monthly and pre-migration database copies;
- `config.ini`, which points at the generated configuration;
- logs, the session secret, temporary files and downloaded resources.

The module registers the whole directory with the host's nightly off-site backup. Automatic Trilium backups stay
enabled. No separate PostgreSQL database or manual SQLite dump is required.

For a full restore, choose an off-site snapshot from before the damage, restore the directory to a temporary
location, stop `trilium-<person>.service`, replace its data directory, restore ownership to
`trilium-<person>:trilium-<person>`, and start the unit.

To restore one of Trilium's own database copies instead:

1. Stop the unit.
2. Remove `document.db`, `document.db-wal` and `document.db-shm` from the data directory.
3. Copy the chosen database from `backup/` to `document.db`.
4. Make it writable and owned by the instance's user and group, then start the unit.

If other desktop or server instances synchronize with the notebook, restore or reinitialize synchronization across
the whole sync cluster. Otherwise a peer holding newer state can overwrite the restored older database.
