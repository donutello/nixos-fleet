# Documents

Paperless-ngx keeps the document archive on its importing host and publishes it through nginx as `docs` below
`fleet.domain`. It performs OCR in Russian and English and indexes the resulting text. Documents arrive through the
web interface, the Nextcloud file action and the HTTP API. The directory consumer is disabled: Paperless does not
watch a folder, fetch mail or communicate with a scanner.

## Signing in on the web

Kanidm is the only web sign-in. The OAuth2 client is `paperless`, the allauth provider is `kanidm`, and the client
uses PKCE with S256. The client secret comes from the shared `kanidm-paperless` agenix secret and is rendered into a
runtime environment file; neither the secret nor the provider JSON enters the Nix store.

A person must belong to Kanidm's `paperless-users` group. Opening the Paperless address redirects them to Kanidm,
where they sign in with their passkey or with a password and one-time code. Their first successful sign-in creates a
Paperless account from Kanidm's short `preferred_username`, without a signup form or email confirmation. There is no
local signup, regular login form or fallback web login.

Membership in `paperless-admins` grants staff and superuser status at sign-in; losing that membership revokes those
flags at the next sign-in. Other names in the `groups` claim are synchronized only with Django groups that already
exist in Paperless. Group synchronization does not itself create Django groups.

Paperless keeps its own Django session after signing in. It does not need to contact Kanidm again for that session,
and allauth's provider-token storage remains off. Removing someone from `paperless-users` stops new authorizations;
an already open Paperless session follows Paperless' own session lifetime. To remove access immediately, also
deactivate the person's Paperless account as described below.

The proxy refuses the Django admin login, the username/password token endpoint and HTTP Basic authentication. These
routes would otherwise leave local-password entry points beside Kanidm.

### Attach an existing Paperless account

Allauth does not attach a social login to an existing account merely because its username matches
`preferred_username`. Before relying on Kanidm for an existing installation, connect each existing account explicitly:

1. While regular login is temporarily available, sign in with the account's existing local credentials.
2. Open **My Profile** from the user dropdown and connect the `kanidm` social account.
3. Sign in through Kanidm once to verify the association, then restore `PAPERLESS_DISABLE_REGULAR_LOGIN=true`.

This module already disables regular login. For a fresh installation or an account that was not connected beforehand,
temporarily override that setting to `false` in the host configuration, perform the connection, and remove the
override immediately afterwards. Do not enable allauth's email-based automatic connection as a substitute: it matches
email addresses, not the required short username.

### Create the administrators

No administrator comes from a password file. On a new installation, create the first administrator before anyone
signs in through Kanidm; Paperless otherwise gives special bootstrap privileges to the first signup on a completely
empty installation.

1. Activate Paperless and let its initial database migration finish.
2. Create the first superuser interactively:

   ```sh
   sudo paperless-manage createsuperuser
   ```

   Use that person's Kanidm short name as the username for clarity. Follow the prompts without putting the password
   in the repository or on a command line. `paperless-manage` must run as root or as the `paperless` user; PostgreSQL
   must be running, but the Paperless service units need not be.

3. Add the person to Kanidm's `paperless-users` and `paperless-admins` groups, then attach the new account to Kanidm
   with the procedure above. Admin-group membership is required if the synchronized superuser and staff flags are to
   remain after subsequent sign-ins.

For another administrator, let that person sign in through Kanidm first. The existing superuser can then open
**Settings → Users & Groups**, edit the account and grant both **Superuser** and **Admin**. Also add the person to
Kanidm's `paperless-admins` group; otherwise the next group synchronization removes those privileges.

Superuser status gives access to all objects and permissions. The separate Admin/staff flag opens system status and
logs; it is not a substitute for Superuser.

### Ordinary account removal

Accounts originate in Kanidm, not in local Paperless signup. To remove someone:

1. Remove their `paperless-users` and `paperless-admins` memberships in Kanidm.
2. In Paperless, use the account's **Edit** action and clear **Active**. This blocks further login and API-token
   authentication while retaining documents, ownership and history.

Delete an account only after considering its documents. Deletion does not delete those documents; it clears their
owner, and ownerless objects can be viewed and edited by all users. Deactivation is the reversible choice.

## Apps and API tokens

Paperless' API tokens are independent of Kanidm and remain the normal credential for apps and scripts. An app that
implements django-allauth's headless OIDC flow may instead authenticate through its `api/auth/` endpoints using the
`kanidm` provider.

To use token authentication:

1. Sign in to the web interface through Kanidm.
2. Open **My Profile** and use the circular-arrow button beside **API Auth Token**.
3. Configure the app for token authentication, or send API requests to the HTTPS `docs` service name with:

   ```text
   Authorization: Token <token>
   ```

A token is not a password. In particular, an app cannot place it in the password field of Basic authentication.
OIDC-created accounts have no usable local password, and the proxy refuses `/api/token/`; obtain and rotate tokens
from **My Profile**, not by posting a username and password.

Each user has at most one API token. Issue an agent's token to an account with only the permissions that agent needs,
and never commit it to the repository.

- **Rotate or revoke:** repeating the circular-arrow action deletes the old token and creates a replacement, so the
  old token stops working immediately. Update the app or agent credential at once.
- **Revoke all of an account's access without replacement:** deactivate the account. Deleting the account also
  removes its token, but has the ownership consequences described above.
- **After importing an export:** regenerate every required token. Document exports deliberately exclude API tokens.

## State and backups

| State | Location | How it is preserved |
|---|---|---|
| Documents, media, search index, generated secret key and export | `/var/lib/paperless` | Included whole in the importing host's nightly restic backup |
| Registered PostgreSQL database | `paperless` | Dumped as `/var/backup/postgresql/paperless.sql.gz` immediately before the nightly backup |
| Portable document export | `/var/lib/paperless/export` | Rewritten by `paperless-exporter.service` and carried inside the data-directory backup |

The generated Django key is `/var/lib/paperless/nixos-paperless-secret-key.env`; restore it with the rest of the data
directory rather than generating a different one. The PostgreSQL cluster itself is not Paperless' state and is not
restored from a raw directory copy. The Kanidm client secret remains an encrypted repository secret and is deployed
again by the configuration.

The exporter has no independent timer. The backup sender starts it before the registered database dump and nightly
snapshot. Its destination is dedicated to exports: the exporter updates changed and added files and deletes files
that no longer belong to the export. A normal run is quiet; there is no separate “export complete” log message.

Running the exporter stops the web server, scheduler, task queue and directory consumer. It activates those units
again on success or failure. In this configuration the consumer remains disabled, while starting the scheduler
brings back the web server and task queue.

Accounts, groups, permissions and allauth social-account associations live in PostgreSQL and are represented in an
export. Stored social-token rows are also exported, although this configuration does not create them because
allauth's token storage is off. DRF API tokens are different: a database backup contains their rows, but the document
exporter deliberately excludes them. The generated secret key and search index are not part of an export either.

## Export before every version change

Run a manual export before changing the Paperless package or version. The first start of a new version can migrate
the database irreversibly, so neither activating an older configuration nor restoring files alone rolls that migration
back.

1. Start the exporter:

   ```sh
   sudo systemctl start paperless-exporter.service
   ```

   Web and API access are interrupted while it runs. The unit is not `Type=oneshot`, so return from `systemctl start`
   does **not** prove that the export has finished.

2. Wait until the unit is no longer active or activating, then inspect its result:

   ```sh
   systemctl show paperless-exporter.service \
     --property=ActiveState \
     --property=Result \
     --property=ExecMainStatus
   ```

   Continue only with `ActiveState=inactive`, `Result=success` and `ExecMainStatus=0`. On any other result, inspect
   `journalctl -u paperless-exporter.service` and resolve the failure before changing the version.

3. Verify the two export metadata files:

   ```sh
   sudo test -s /var/lib/paperless/export/manifest.json
   sudo test -s /var/lib/paperless/export/metadata.json
   ```

   `metadata.json` is written after the document loop and records the export's full Paperless version. Its presence
   alone does not override a failed unit result.

4. Only after all those checks pass, activate the version change.

An export is not a cross-version upgrade mechanism. Import it only into the same Paperless version that produced it;
the importer merely warns on a version mismatch and can then fail. Keep the pre-change export for recovery into that
same version, and make a fresh export after the new version has been verified.

## Restore from the nightly database and files backup

Use this procedure to recover the live service, including its generated key and other data-directory state. Use the
[root restore procedure](../restic-backup/README.md#restore-a-service) to select and stage the snapshot; it also covers
reaching the other server's repository by address when DNS is unavailable and loading the PostgreSQL dump.

1. Choose a snapshot dated before the loss, never merely the latest one. Restore these paths into staging:

   - `/var/lib/paperless`
   - `/var/backup/postgresql/paperless.sql.gz`

   The registered database name is `paperless`. Restore the whole data directory rather than only its media or export
   subdirectory.

2. Quiesce every Paperless writer:

   ```sh
   sudo systemctl stop \
     paperless-exporter.service \
     paperless-task-queue.service \
     paperless-scheduler.service
   ```

   Stopping the scheduler also stops the web server through its unit dependency, but does not stop the task queue.
   The consumer is disabled and must not be started. `paperless-secret-key.service` only creates the key when it is
   missing and holds no data open.

3. Replace the live data directory with the staged `/var/lib/paperless`, preserving restored ownership, modes and
   ACLs. Do not merge it with a newer live tree. Put the database dump back at
   `/var/backup/postgresql/paperless.sql.gz`, then drop and reload the `paperless` database with the root and
   [database](../postgresql/README.md#restoring-a-registered-service-database) restore procedures. Do not use
   `pg_restore`.

4. Reapply the declared database ownership and connection restrictions:

   ```sh
   sudo systemctl restart postgresql-setup.service
   ```

5. Before starting Paperless, confirm that the restored data directory contains its media, index and generated secret
   key, and inspect the restored database for the expected documents and accounts.

6. Start the scheduler:

   ```sh
   sudo systemctl start paperless-scheduler.service
   ```

   Its startup performs any pending migration and search-index check, and its declared dependencies start the task
   queue and web server. The directory consumer stays off.

7. Verify document downloads, text search, tags, notes and administrator sign-in through Kanidm. Then check the
   Nextcloud action and an authenticated API-token request before returning the service to normal use.

## Restore by importing an export into a fresh Paperless

Use this route when the live database and data directory are unavailable but a complete export remains. It is a fresh
installation procedure, not a way to merge documents into an existing archive.

1. Read the export's `metadata.json` and deploy the **same Paperless version** that created it. Start with completely
   empty Paperless databases and document directories. Activate the configuration once so PostgreSQL, the service
   directories and the initial schema exist, but create no superuser and add no documents.

2. Make the export available at `/var/lib/paperless/export`, restoring that directory from a dated restic snapshot if
   necessary. Both `manifest.json` and `metadata.json` must be present. A directory without `manifest.json` is not a
   usable export.

3. Stop the writers as in the nightly-backup restore:

   ```sh
   sudo systemctl stop \
     paperless-exporter.service \
     paperless-task-queue.service \
     paperless-scheduler.service
   ```

4. Run the importer through the module's wrapper, leaving PostgreSQL running:

   ```sh
   sudo paperless-manage document_importer /var/lib/paperless/export
   ```

   The importer warns rather than enforcing every precondition. Do not continue past warnings about existing users or
   documents, or about a version mismatch: return to an empty installation of the export's exact version instead.

5. Start the service again:

   ```sh
   sudo systemctl start paperless-scheduler.service
   ```

   The importer loads the documents and database records and updates the search index. The scheduler starts the web
   server and task queue; the consumer remains disabled.

6. Verify document counts, downloads, OCR text, tags, notes and search. The import restores users, groups,
   permissions and allauth social-account associations, so imported accounts can sign in through the same Kanidm
   client once the configuration and shared client secret are present. It does **not** restore API tokens: reissue
   every required token as described above. The search index is rebuilt, and the fresh installation retains its own
   generated secret key.
