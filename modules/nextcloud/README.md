# Files and office

Nextcloud serves the `cloud` name below `fleet.domain`. Its applications, sign-in provider, sharing policy, database
connection and OnlyOffice connector are managed in Nix; do not install applications or change those settings through
the web interface. Shares, security keys, device credentials and connected-account tokens are administered through
the procedures below.

OnlyOffice Document Server is used through Nextcloud at the `office` name below the same domain. It keeps no documents
of its own: open documents are saved into Nextcloud as people work.

## Signing in

### People, on the web and in apps

Ordinary accounts sign in through Kanidm. The web login page goes directly to Kanidm; there is no Nextcloud password
form and no alternative provider. A person must belong to Kanidm's `nextcloud-users` group. At their first sign-in,
Nextcloud creates an account under their Kanidm short name, or adopts an existing Nextcloud account with exactly that
name and keeps its data. Do not create a local account with a person's Kanidm short name before their first sign-in.

Nextcloud does not store or refresh Kanidm's tokens. Its own session remains valid independently, and a remembered web
device expires after 15 days without activity while activity keeps it alive. While Kanidm is unavailable, existing
sessions and application passwords keep working, but a new sign-in cannot start.

Phone and desktop applications use Nextcloud Login Flow v2: choose the cloud server, approve the sign-in in the
browser through Kanidm, and let the application store the resulting application password. DAVx⁵ uses an application
password created under **Personal settings → Security → Devices & sessions**. None of these clients needs the person's
Kanidm tokens or a Nextcloud account password.

The following credentials intentionally remain separate from Kanidm:

- Nextcloud application passwords and logged-in application sessions;
- Nextcloud's SMTP account and the OnlyOffice signing key;
- each person's Paperless API token;
- administrative `nextcloud-occ` commands on the cloud host.

### Administrators

Members of Kanidm's `nextcloud-admins` group administer Nextcloud. They also have to be in `nextcloud-users`. Kanidm
sends both as the claim `nextcloud_groups`, and Nextcloud gives or takes its `admin` group at each sign-in. A change in
Kanidm therefore waits for the person's next sign-in; to take the rights at once:

```sh
sudo nextcloud-occ group:removeuser admin "$uid"
```

Rights given with `group:adduser` last only until that person signs in again. No account has a password in Nextcloud.
While Kanidm is unavailable, administer it with `nextcloud-occ` on the cloud host.

### Add, suspend and remove people

Create or remove people and change their Kanidm group membership using the sign-in service's procedures. Adding a
person to `nextcloud-users` permits their first sign-in; removing them from it prevents subsequent OpenID Connect
sign-ins. Group and claim mappings are managed by `cloud-provisioning.service` and must not be edited in Nextcloud's
provider settings.

Removing someone in Kanidm does not end an existing Nextcloud session. To suspend access immediately, also disable the
Nextcloud account:

```sh
sudo nextcloud-occ user:disable "$uid"
```

Disabling preserves settings and files and can be reversed with `user:enable`. Public-link and email shares stop
working, internal shares continue, and active sessions are invalidated within five minutes. Revoke any device entries
that remain untrusted under the account's **Devices & sessions** page.

Before permanent deletion, copy any files and shares that must survive and remove the person in Kanidm as well. Then:

```sh
sudo nextcloud-occ user:delete "$uid"
```

Deletion removes the account and its data, including owned files and files already shared. The web interface's undo
button lasts only a few seconds and `occ` offers no grace period. Deleting only the Nextcloud account lets a later
Kanidm sign-in create a new, empty account.

### Application passwords and sessions

Manage desktop, phone and DAVx⁵ credentials under **Personal settings → Security → Devices & sessions**:

- create one device-specific password per manually configured device and enter it immediately; Nextcloud shows it only
  at creation;
- rotate one by creating a replacement, updating the client and revoking the old device entry;
- revoke the relevant device or session entry when a device or credential is no longer trusted.

Removing someone from Kanidm does not revoke untrusted device credentials. Revoke those entries explicitly
during compromise recovery.

## Sharing and uploads

Typing a name in the share dialogue can suggest every account on the server. Federated sharing with accounts on other
Nextcloud servers remains available.

A new public link is read-only unless its owner allows more. The owner can instead allow upload and editing, or choose
**File drop** on a folder. File Drop gives unauthenticated uploaders no view of the folder's existing contents. Such
uploads are not chunked and count against the folder owner's quota.

New public links receive a 30-day expiry by default. Expiry is not enforced: the owner can choose another date or
clear it. An approaching expiry can be extended again.

A file may be 32 GB. Nextcloud's push service notifies connected clients of changes, and maintenance jobs use the
configured 02:00 maintenance window. Full-text search is indexed in Nextcloud's PostgreSQL database; after the initial
index is built, cron picks up changes. No separate search server or always-running live indexer is required.

The application store, automatic application updates, update checker, announcements and usage survey remain disabled.
Application changes arrive only with a deployed configuration.

## Nextcloud's SMTP credential

Nextcloud sends password resets, share notices and form answers through the `mail` name below `fleet.domain` on port
465 with implicit TLS and authentication. It uses a dedicated Stalwart **User** account with an independent random
password and a finite mailbox quota. Create or maintain that account through the
[mail service procedures](../stalwart-mail/README.md#service-mailboxes).

The account's full address is the SMTP username and belongs in the importing host's
`services.nextcloud.settings.mail_smtpname`. Its local part belongs in
`services.nextcloud.settings.mail_from_address`; together with the configured `mail_domain`, that produces the sender
address. This module supplies neither setting, so the host must set both. These values are configuration, not secrets.
The envelope sender must belong to the authenticated account or one of its aliases.

The cloud host's `cloud-smtp.age` contains only the account's bare password. To install or rotate it:

1. Generate a fresh password and set it on the dedicated Stalwart account.
2. From the fleet repository root, select the cloud host's secret directory and edit the file:

   ```sh
   read -rp 'Cloud host directory under secrets/: ' CLOUD_HOST
   (
     cd secrets
     agenix -e "${CLOUD_HOST}/cloud-smtp.age"
   )
   unset CLOUD_HOST
   ```

   Save only the bare password. Nextcloud's credential reader trims surrounding whitespace, including a trailing
   newline.
3. Deploy the changed secret and configuration, then load the new PHP-FPM credentials on the cloud host:

   ```sh
   sudo systemctl restart phpfpm-nextcloud.service
   ```

The cron service receives current credentials on its next timer run. Restarting `cloud-secrets.service` is not needed
for this credential: that unit renders the OnlyOffice settings only.

To test delivery, save a personal email address and use **Administration settings → Email Server → Send email**.
Inspect Nextcloud's side with:

```sh
journalctl -t Nextcloud
```

For a difficult authentication or sender rejection, temporarily set `mail_smtpdebug = true` and `loglevel = 0`, deploy
and repeat the test, then remove that diagnostic change and restore the previous log level, normally `2`. Also inspect
the corresponding Stalwart account and delivery logs.

## Kanidm client credential

The OAuth2 client is named `nextcloud`. Its confidential-client secret is the shared agenix file
`secrets/shared/kanidm-nextcloud.age`, read by both the sign-in host and the cloud host. The provisioning unit passes
it to `user_oidc:provider` through a systemd credential; the value never enters the Nix store or a command-line
argument.

Rotate it with the sign-in module's OAuth2 client-secret procedure, deploying the changed shared file to both hosts.
After the sign-in host has applied the new client secret, update Nextcloud's encrypted provider record:

```sh
sudo systemctl restart cloud-provisioning.service
```

New sign-ins fail while the two sides hold different values. Existing Nextcloud sessions and application passwords are
unaffected. Finish by signing out of a test browser session and signing in through Kanidm again.

## OnlyOffice signing credential

The connector uses the HTTPS URL of the `office` name below `fleet.domain`, with a trailing slash, as its Document
Server address. Requests between Nextcloud and the Document Server are signed with the same secret, and intermediate
versions are force-saved while people edit.

Use a fresh high-entropy random secret. The cloud host's `office-jwt.age` and the Document Server host's file of the
same name must decrypt to the same value. The Nextcloud renderer removes trailing CR/LF characters, matching the
Document Server's file handling; do not put any other whitespace or text around the secret.

The connector reads `onlyoffice.jwt_secret` from Nextcloud's `config.php` when no application setting exists. Do not
duplicate it as an application setting. A non-empty application setting takes precedence, so on an installation that
once had one, remove the stale value once:

```sh
sudo nextcloud-occ config:app:delete onlyoffice jwt_secret
```

To rotate the shared key, first have everyone close documents being edited. Generate a fresh value and edit the cloud
host's file from the fleet repository root:

```sh
read -rp 'Cloud host directory under secrets/: ' CLOUD_HOST
(
  cd secrets
  agenix -e "${CLOUD_HOST}/office-jwt.age"
)
unset CLOUD_HOST
```

If the Document Server runs on another host, update its `office-jwt.age` too. Deploy every changed secret. Existing
tokens stop validating as the two sides change, so apply the following restarts back to back.

On the cloud host:

```sh
sudo systemctl restart cloud-secrets.service
sudo systemctl restart phpfpm-nextcloud.service
```

On the office host:

```sh
sudo systemctl restart onlyoffice-docservice.service
sudo systemctl restart onlyoffice-converter.service
```

When both roles share a host, run all four commands there. Cron needs no separate restart. Finish by opening, editing
and saving a document through Nextcloud.

## Paperless connected-account credentials

The Paperless Files action is configured separately for each Nextcloud user; there is no shared API token. Under
**Personal settings → Connected accounts**, enter:

- **Server URL**: the HTTPS URL of the `docs` service name below `fleet.domain`;
- **Authorization token**: that person's own Paperless API token.

In Paperless, open **My Profile** and use the circular-arrow control to create or re-create the token. Re-creating it
immediately invalidates the previous token everywhere, including the Nextcloud action and any agent or export script
that used it. Update every such consumer after rotation. Tokens can also be managed or deleted in the Paperless Django
administration interface. A Paperless export does not include API tokens, so issue them again after an import.

The Files action appears only when both connected-account fields are filled. Verify a new or rotated token by selecting
a test file in Nextcloud Files and sending it through the Paperless action. A failed upload produces an application
error notification and is also logged in `journalctl -t Nextcloud`.

## State and nightly backup

The module registers the whole of `/mnt/bulk/nextcloud` and the `nextcloud` PostgreSQL database with the nightly
backup. The database is dumped immediately before that backup.

| Location | What must survive a restore |
|---|---|
| `/mnt/bulk/nextcloud/config/config.php` | Nextcloud's installation state and configuration |
| `/mnt/bulk/nextcloud/data` | People's files and application data |
| `nextcloud` database | Accounts, shares, the OpenID Connect provider record, application settings and the complete full-text search index |
| `/mnt/bulk/nextcloud/.fulltextsearch-indexed` | Only the flag recording that the initial index was built; it is not the index |

The full-text search platform stores its index in the `nextcloud` database. There is no separate search server or
on-disk index to restore.

`config/override.config.php` is a generated symlink into the Nix store and is recreated by tmpfiles. `store-apps` is
unused with the application store disabled, old `apps` and `nix-apps` trees are removed by setup, and preview caches
under `data/appdata_*` can be generated again. Applications themselves come from the deployed store paths.

The office module registers no OnlyOffice files or database with the nightly backup. Its working state is not restored;
the documents being edited belong in Nextcloud.

Restore `config` and `data` with numeric ownership, modes and ACLs preserved. Their owner is `nextcloud:nextcloud`; the
home, config and data directories are mode 0750. Parent directories must be owned by root or `nextcloud`, or tmpfiles
refuses to populate them. Restore the database dump from the same chosen snapshot as `config.php` and the files.

## Restore Nextcloud

Use the [common restore procedure](../restic-backup/README.md#restore-a-service) to choose a snapshot by a date before
the loss, reach the repository when DNS is unavailable and restore into staging. Select these original paths:

```text
/mnt/bulk/nextcloud/config
/mnt/bulk/nextcloud/data
/var/backup/postgresql/nextcloud.sql.gz
```

Also restore `/mnt/bulk/nextcloud/.fulltextsearch-indexed` when the chosen snapshot contains it. Never use `latest`
merely because it is newest. Then perform these Nextcloud-specific steps on the cloud host.

1. Have everyone close OnlyOffice editing sessions. Stop the timer first, followed by every Nextcloud file or database
   writer. Leave PostgreSQL running for the database restore.

   ```sh
   home=/mnt/bulk/nextcloud

   sudo systemctl stop nextcloud-cron.timer
   sudo systemctl stop \
     nextcloud-cron.service \
     nextcloud-setup.service \
     nextcloud-update-db.service \
     phpfpm-nextcloud.service \
     nextcloud-notify_push_setup.service \
     nextcloud-notify_push.service \
     cloud-provisioning.service \
     cloud-search-index.service
   sudo systemctl stop redis-nextcloud.service
   ```

2. Keep the replaced directories aside until verification succeeds. This assumes the common procedure restored the
   selected paths beneath `$staging`.

   ```sh
   previous="/mnt/bulk/nextcloud.before-restore.$(date +%s)"
   sudo install -d -m 0750 -o nextcloud -g nextcloud "$previous"
   sudo mv "$home/config" "$home/data" "$previous/"
   sudo cp -a "$staging$home/config" "$home/config"
   sudo cp -a "$staging$home/data" "$home/data"

   if [ -f "$staging$home/.fulltextsearch-indexed" ]; then
     sudo cp -a "$staging$home/.fulltextsearch-indexed" "$home/.fulltextsearch-indexed"
   else
     sudo rm -f "$home/.fulltextsearch-indexed"
   fi

   sudo rm -f "$home/config/override.config.php"
   sudo systemd-tmpfiles --create
   sudo chown -R nextcloud:nextcloud "$home/config" "$home/data"
   sudo chmod 0750 "$home" "$home/config" "$home/data"
   ```

   Do not start Nextcloud against a partial copy. If copying fails, the previous directories remain under `$previous`
   and the selected snapshot remains under `$staging`.

3. Load `/var/backup/postgresql/nextcloud.sql.gz` using the
   [registered-database restore procedure](../postgresql/README.md#restoring-a-registered-service-database). Its dump
   contains database creation and ownership statements; do not use `pg_restore`. Rerun `postgresql-setup.service`
   afterwards as that procedure directs, so database ownership and connection restrictions are reapplied.

4. Inspect the restored files and database before reopening the web service:

   ```sh
   sudo nextcloud-occ status
   sudo nextcloud-occ app:list
   sudo nextcloud-occ fulltextsearch:check
   sudo nextcloud-occ fulltextsearch:test
   ```

   The expected accounts, files, shares and declaratively installed applications must be present. If the search checks
   fail although files and database rows are correct, rebuild the disposable index:

   ```sh
   sudo nextcloud-occ fulltextsearch:index -r
   ```

   Here `-r` selects non-interactive operation; it does not reset the index. Do not use `fulltextsearch:reset` merely
   to inspect a problem: that command discards index state.

5. Start the services and scheduled work:

   ```sh
   sudo systemctl start redis-nextcloud.service
   sudo systemctl start nextcloud-setup.service
   sudo systemctl start phpfpm-nextcloud.service
   sudo systemctl start nextcloud-notify_push_setup.service nextcloud-notify_push.service
   sudo systemctl restart cloud-provisioning.service
   sudo systemctl start cloud-search-index.service
   sudo systemctl start nextcloud-cron.timer
   ```

6. Verify end to end: sign in through Kanidm, open a restored file, inspect a share and its expiry, open and save an
   OnlyOffice document, run a full-text search, send a Paperless test file and send an SMTP test message. Check that
   an admin sees **Administration settings**. Changes made after the selected snapshot are naturally absent.

7. Only after verification, remove `$previous`, `$staging` and any temporary `/etc/hosts` entry added for repository
   access.

## Connector update check

The deployed OnlyOffice connector is rewritten by [the package overlay](../../overlays/default.nix). The rewrite
removes JPEG from the conversion targets of `htm`, `html` and `md`, because OnlyOffice's converter can crash on those
inputs and its thumbnails would replace Nextcloud's own text previews. [The patch beside this README](onlyoffice-connector.patch)
records the same edit but is not itself applied by a package.

After every connector update, first verify the deployed format table:

```sh
sudo nextcloud-occ status >/dev/null
webroot=$(sed -n 's/^cd \(.*\)$/\1/p' "$(type -P nextcloud-occ)")
jq 'map(select(.name | IN("htm", "html", "md")) | {name, convert})' \
  "$webroot/nix-apps/onlyoffice/assets/document-formats/onlyoffice-docs-formats.json"
```

The connector is an extra application under `nix-apps`, not a bundled application under `apps`. The three `convert`
arrays must contain no `jpg` entry.

Then place two fixed test files in a test account:

```text
preview-test.html: <html><body><h1>preview test</h1></body></html>
preview-test.md:   # preview test
```

Open each file in Files while watching the Document Server on the office host:

```sh
journalctl -f -u onlyoffice-docservice.service -u onlyoffice-converter.service
```

Watch Nextcloud's side on the cloud host with:

```sh
journalctl -f -t Nextcloud
```

With the rewrite, neither file produces Document Server conversion traffic. Markdown renders through Nextcloud's own
text preview. HTML normally has no preview image because the enabled core preview providers have no HTML provider; the
required check is the absence of an OnlyOffice request, not a replacement HTML thumbnail.

Without the rewrite, the connector requests JPEG conversion through the Document Server; crash-prone inputs show
converter or x2t failures in those journals. If stale cached previews hide a request, clear them on the cloud host:

```sh
sudo nextcloud-occ preview:cleanup
```

This removes all generated previews, which Nextcloud then regenerates on demand. If an unpatched connector no longer
routes these previews to OnlyOffice, the overlay rewrite and the unapplied patch file are no longer needed and can be
removed together.

## Upgrade Nextcloud's major version

A new Nextcloud major is reported by the version-maintenance process, not bumped automatically. Its upgrade changes the
database irreversibly: a configuration rollback does not roll back the data.

1. Move only one major at a time. Reach the newest point release of the installed major before moving to the next.
2. Confirm releases compatible with the successor exist for every configured third-party application, particularly the
   three pinned full-text-search applications, `user_oidc`, the OnlyOffice connector and the Paperless integration. The
   Nix application's declared version-range check must also pass at evaluation time.
3. Make a fresh database dump and send a new off-site snapshot before activating the new package:

   ```sh
   sudo systemctl start restic-backups-nightly.service
   restic-nightly snapshots
   ```

   Confirm that the new snapshot contains the current `nextcloud` dump and Nextcloud tree.
4. Ensure Nextcloud is not already in maintenance mode, then activate the new configuration. Setup refuses to run when
   maintenance mode is on rather than silently clearing a previous failed upgrade.
5. Activation runs `occ upgrade`, which performs Nextcloud's database migration and enabled-application migrations. It
   also enables every configured application. The database-update unit adds missing columns, indices and primary keys.
   There is no application store or automatic application updater to run afterwards.
6. Verify the result:

   ```sh
   sudo nextcloud-occ status
   sudo nextcloud-occ app:list
   sudo nextcloud-occ fulltextsearch:check
   sudo nextcloud-occ fulltextsearch:test
   ```

   Check that installation status is healthy and every configured application is enabled. Sign in through Kanidm as
   an admin and open **Administration settings**. Repeat the connector preview test above, open and save a document
   through OnlyOffice, exercise the Paperless action, run a search and send a test email.
7. If an upgrade fails with maintenance mode left enabled, fix its cause before clearing the mode:

   ```sh
   sudo nextcloud-occ maintenance:mode --off
   ```

   Restore from the pre-upgrade snapshot if the result cannot be repaired; do not attempt a database downgrade.

A PostgreSQL major upgrade is a separate manual procedure in the
[database README](../postgresql/README.md#upgrading-postgresqls-major-version).
