# Vikunja

Vikunja holds plans for real-world jobs: a project per build, trip, purchase or move, with tasks, due dates,
priorities, labels, assignees and repeats. Keep code work in the repository's tickets. When such a project also has
real-world steps, link its Vikunja project from the repository's `AGENTS.md`.

Decisions belong only in repository records; a task or project may link to one. Personal notebooks, shared wiki pages
and the notes and tasks of people who use only those other tools stay in their own homes.

A one-off to-do needs no project and no agent. Add it to Vikunja's **Inbox**, either through quick add or through the
phone's reminders app. Agents write only when their person asks; an automated plan proposed from a chat is written
only after that person approves it.

## Prepare sign-in and mail

The host sets `homelab.vikunja.mailbox` to the full address of a dedicated service mailbox. Create that mailbox in the
fleet's mail admin page with an independent random password; Vikunja uses the address as both its SMTP login and its
sender address.

Declare these files in the fleet's secrets list:

| File | Contents | Readers |
|---|---|---|
| `secrets/shared/kanidm-vikunja.age` | The bare OAuth2 client secret, with no variable assignment | The sign-in host, this host and the admins |
| `secrets/<host>/vikunja-session.age` | One `VIKUNJA_SERVICE_SECRET=<a random value>` assignment | This host and the admins |
| `secrets/<host>/vikunja-smtp.age` | One `VIKUNJA_MAILER_PASSWORD=<the mailbox's password>` assignment | This host and the admins |

Generate the client and session secrets independently, for example with `openssl rand -base64 48`. Keep the session
secret stable: replacing it signs out every browser session, although CalDAV and API tokens remain valid. Never put
these values in `services.vikunja.settings`, which is readable in the Nix store.

After changing a secret, deploy it and restart `vikunja.service`. For a client-secret rotation, deploy the shared file
to both readers before restarting Vikunja. For an SMTP password rotation, change the mailbox password and its secret
together.

An administrator creates people in Kanidm and adds them to `vikunja-users`. Instance administrators also belong to
`vikunja-admins`. These groups reach Vikunja as teams; the free version has no claim-driven instance administrator, so
host administration uses the CLI described below.

## Sign in

Open `https://plans.<domain>` and choose **Kanidm**. Sign in with the person's passkey, or their Kanidm password and
one-time code. There is no Vikunja password form, self-registration or fallback login.

At the first sign-in, Vikunja takes the person's short Kanidm username. An existing Vikunja account with that name is
linked and keeps its data; otherwise Vikunja creates the account and its **Inbox** project. Vikunja keeps its own
session afterwards and does not ask Kanidm to refresh it.

To skip the provider-selection page, append `?redirectToProvider=kanidm` to the sign-in URL and bookmark the result.
While Kanidm is unavailable, existing Vikunja sessions continue but nobody can start a new one.

## Phone and CalDAV

Install the web app to the phone's home screen from the browser's share or menu action. Use it to add and complete
tasks.

For reminders in the phone's own app, use a separate CalDAV token for each phone:

1. In Vikunja, open **Settings → CalDAV** and select **Create a CalDAV token**.
2. Copy the token immediately; it is shown only once. Name tokens so that a lost phone identifies the one to revoke.
3. Use the CalDAV URL and username shown on that page. The URL has the form
   `https://plans.<domain>/dav/principals/<username>/`; the password is the new token.
4. To revoke a token, delete it on the same page. Rotation is creating a replacement and deleting the old token.

These tokens authenticate directly against Vikunja, so they work with password login disabled. They are separate from
agent API tokens. Bot users cannot use CalDAV.

On an iPhone, add an **Other → CalDAV** account in Reminders' account settings, using the URL and credentials above.
Once its lists appear, make **Inbox** the default list in Reminders' settings. A reminder added to that list, including
one dictated to Siri, lands in Vikunja and rings as a phone alert.

On Android, install DAVx5 and Tasks.org. Add the CalDAV account to DAVx5 with the same URL and credentials, enable the
wanted project lists and open them through Tasks.org. Its widget and quick add can write directly to **Inbox**.

## Quick add

Use Vikunja's quick-add box for a task without opening a project first. Its natural-language input accepts a due date,
time and label in one line:

```text
buy milk tomorrow at 18:00 *shopping
```

Without another project selected, the task goes to **Inbox**. Projects can be viewed as a list, table, kanban board or
Gantt chart.

## Agent bots and tokens

Each person owns the bot their agents use, so task history names the bot rather than the person. Vikunja bots are
created inside Vikunja, not Kanidm: they have no interactive sign-in, password, email or CalDAV access.

1. As the owner, open **Settings → Bots** and create the bot. Its username receives the `bot-` prefix.
2. Mint an API token for that bot and set its expiry ten years from the issue date. Vikunja requires an expiry date but
   imposes no shorter maximum.
3. Grant only the route groups the work needs:
   - `projects`
   - `tasks`
   - `labels`
   - `tasks_labels`
   - `tasks_comments`
   - `tasks_assignees`
   - `mcp` with `access`, so the token can use Vikunja's MCP server

   Within the first six groups, grant only the required `read_all`, `read_one`, `create`, `update` and `delete`
   actions. Do not grant `tokens`, `users`, `webhooks`, sharing groups, attachment or avatar groups. Administration
   routes are not available to API tokens. Without `users`, assignee changes require already-known user IDs or email
   addresses rather than general account lookup.
4. Copy the `tk_` token immediately; it cannot be read again. Store it only on that owner's agent box, never in a
   repository or a shared secret.

Revoke a token in **Settings → API Tokens** or the owning bot's page. Rotate by creating its replacement, moving the
agent to it and deleting the old token. Deleting a bot also removes its tokens.

## Disable or remove an account

Removing someone from Kanidm stops new sign-ins, but an existing Vikunja session lives out its own lifetime. To revoke
access immediately while preserving the account's data, also disable the Vikunja user.

While `vikunja.service` is running, execute the CLI as its dynamic user:

```sh
sudo -u vikunja vikunja user list
sudo -u vikunja vikunja user change-status <user-id> --disable
```

Use `--enable` to restore access. A person's owned bot can instead be deleted from that person's **Settings → Bots**.

Deletion is irreversible:

```sh
sudo -u vikunja vikunja user delete <user-id> --now
```

Follow its confirmation prompt. This removes the user's owned projects and tasks, bots, tokens, memberships, shares
and other account data. Projects shared with other people survive, with ownership or administration transferred to a
remaining user.

## Data and restore

The nightly backup contains the `vikunja` PostgreSQL database dump and `/var/lib/vikunja/files`. The database holds
accounts, projects, tasks, comments, labels, tokens and trash. The files directory holds attachments, uploaded avatars
and project backgrounds. Logs are in the journal; nothing else needs preserving.

To restore, choose a snapshot from before the loss, stop `vikunja.service`, restore the database dump into an empty
`vikunja` database and copy the files directory back with its ownership preserved. Check the projects and attachments,
then start the service. The repository secrets must also be present; they are configuration, not generated Vikunja
state.

## Outbound connections

Ordinary operation contacts only the fleet's Kanidm issuer and its SMTP server. The package has no update checker and
no licence key is configured, so it makes no licence or telemetry call. Sentry, Unsplash, migration importers and
user-created webhooks are disabled. New accounts use locally generated initial avatars. Vikunja versions arrive with
the fleet's lock update.
