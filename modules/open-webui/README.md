# Model chat

Open WebUI serves the chat page at the `ai` name below `fleet.domain`, on whichever host imports this module. It uses
the registered PostgreSQL database `open-webui` and reaches the models through the main AI gateway configured by
`fleet.inference.main.baseUrl`.

Kanidm is the only interactive sign-in. Open WebUI's password form, password authentication, local sign-up and
first-run local administrator form are disabled; there is no fallback password account.

For the chat page's gateway credential, follow the
[token-rotation procedure](../nginx-edge/README.md#rotate-the-chat-applications-token) in the web README. Open WebUI reads
that token at startup. Its Kanidm client uses the shared `kanidm-open-webui` secret; the
[Kanidm README](../kanidm/README.md) covers client secrets and group administration.

## Sign in on the web

1. Open the chat page's HTTPS URL and choose **Kanidm**.
2. Complete the Kanidm sign-in with a passkey, or with a password and one-time code.
3. After the redirect back to Open WebUI, the chat page uses its own session. It lasts four weeks from sign-in and is
   not extended by activity.

A person must belong to `open-webui-users`. Their first sign-in creates an Open WebUI account named after their short
Kanidm username. An existing Open WebUI account with the same primary mail address is linked to that Kanidm identity.
An administrator belongs to both `open-webui-users` and `open-webui-admins`: the first grants access and releases the
client's scopes, while the second grants the administrator role.

Open WebUI promotes the first account in an empty database to administrator. The first sign-in should therefore be by
someone who belongs to both groups.

While Kanidm is unreachable, nobody can sign in anew. Existing Open WebUI sessions continue for their own lifetime.
Removing a person from the Kanidm groups prevents later sign-ins but does not shorten a session that is already open.

## Install and sign in as an app

Open WebUI has no separate first-party native desktop or mobile client for a server instance. The instance itself is a
progressive web app, installed from its browser page:

- **Desktop Chrome or Edge:** use the install icon in the address bar, or **Menu → Install Open WebUI**.
- **Android Chrome:** use **Menu → Add to Home Screen** or **Install app**.
- **iPhone or iPad:** open the page in Safari and use **Share → Add to Home Screen**. Safari is the browser that
  supports installation on iOS.

The installed app uses the same Kanidm redirect flow as the browser page. After that flow completes, its own four-week
session applies in the same way. API keys are programmatic credentials, not an alternative web or app sign-in, and this
configuration does not enable them.

## Add or remove access

Add a person to `open-webui-users` in Kanidm; no separate Open WebUI account-creation step is needed. Add administrators
to both groups as described above.

To remove someone:

1. Remove them from both Open WebUI groups in Kanidm. This stops new sign-ins.
2. If their current session must end before its four-week expiry, delete or disable their account through Open WebUI's
   administrator user-management page as well.
3. Review their uploaded files, knowledge bases and other retained content separately. Account deletion removes the
   user, chats and related account records, but uploaded files, knowledge bases, notes, folders, memories and workspace
   items can remain without an owner.

## State and backups

The `open-webui` PostgreSQL database is dumped immediately before the importing host's nightly backup and is the chat
page's **only backed-up service state**. It contains accounts, chats, prompts, profile images, knowledge metadata and
OAuth session records. Configuring PostgreSQL for the application does not by itself move the default Chroma vector
store into PostgreSQL.

The NixOS module's state directory is `/var/lib/open-webui`. It is not included in the nightly backup. In particular,
the following remain outside the database dump:

| Path | Contents |
|---|---|
| `/var/lib/open-webui/.webui_secret_key` | The locally generated signing and encryption key used when no explicit secret key is configured |
| `/var/lib/open-webui/data/audit.log` | The audit history; file audit logging is enabled by default |
| `/var/lib/open-webui/data/cache` | Application and model caches, including speech-model data |
| `/var/lib/open-webui/data/uploads` | Attachment, knowledge-source and generated-image bytes held by local storage |
| `/var/lib/open-webui/data/vector_db` | The default local Chroma vector index used for knowledge retrieval |
| `/var/lib/open-webui/hf_home` | The Hugging Face model cache |
| `/var/lib/open-webui/static` | Static application assets |
| `/var/lib/open-webui/transformers_home` | The sentence-transformers model cache |

Caches can be populated again; that does not make uploaded or generated file content recoverable.

Consequently, restoring only the database onto an empty state directory recovers accounts, chats, prompts, profile
images and knowledge metadata, but not user-visible file content. Attachment and generated-image downloads or
previews whose bytes are gone remain broken, as do knowledge-source downloads. With the default Chroma store,
knowledge retrieval has no vectors until the knowledge bases are reindexed; their source documents must be uploaded
again because those bytes and Chroma's stored chunk data were outside the database. The previous audit log is absent.

If `.webui_secret_key` is generated anew, existing login sessions are invalidated. OAuth data encrypted under the old
key also becomes undecryptable where no separate encryption key was configured.

Offline mode prevents automatic model downloads without disabling Kanidm sign-in or access to the configured gateway.
A fresh state directory has no embedding model, so knowledge retrieval and document analysis require an embedding model
to be supplied before those features can work.

A fresh installation starts with a new, empty database. This module imports no old accounts, chats, uploads or other
application state.

## Restore the database

Use the [common service-restore procedure](../restic-backup/README.md#restore-a-service), selecting a snapshot by its date
from before the loss rather than `latest`. The service-specific values are:

| Item | Value |
|---|---|
| Dump in the snapshot | `/var/backup/postgresql/open-webui.sql.gz` |
| Registered database | `open-webui` |
| Service unit | `open-webui.service` |
| State folders to restore | None; only the database is backed up |

1. Restore that dump into staging with the common procedure. Do not treat `/var/lib/open-webui` as restorable backup
   content.
2. Stop `open-webui.service` and its other writers, but leave PostgreSQL running.
3. Put the dump at `/var/backup/postgresql/open-webui.sql.gz`, then follow
   [Restoring a registered service database](../postgresql/README.md#restoring-a-registered-service-database). The dump
   is a gzip-compressed plain SQL script made by `pg_dump -C`; drop the existing database with `FORCE` and feed the
   script to `psql` through the `postgres` maintenance database. Do not use `pg_restore`.
4. Restart `postgresql-setup.service` as that procedure directs, so registered-database ownership and connection
   restrictions are reapplied.
5. Inspect the restored accounts and chats. Start `open-webui.service`, sign in through Kanidm as an administrator,
   open an existing chat, then send a short prompt and confirm that an answer streams through the gateway.
6. Where the state directory was also lost, check and record the expected attachment, generated-image, knowledge
   retrieval, audit-history and session losses described above rather than treating the database-only restore as a
   complete file recovery.
