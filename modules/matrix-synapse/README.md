# Chat

Each importing host runs Synapse for Matrix accounts and rooms, together with Matrix Authentication Service (MAS).
Element is published as `chat` below `fleet.domain`; the homeserver API is `https://matrix.` followed by that domain,
and MAS is published as `auth`. Synapse delegates authentication to MAS, which delegates the person's sign-in to the
fleet's Kanidm issuer.

Matrix has no local password login, registration tokens, guest access or fallback sign-in. The first successful
Kanidm authorization creates the account under the person's short Kanidm username. If that account already exists
and has no conflicting upstream identity, MAS links it and preserves its data. Only members of Kanidm's
`matrix-authentication-service-users` group can authorize a new sign-in.

The Admin API is available only through Synapse's loopback listener. Run administrative commands on the importing
host over SSH; nginx refuses public Admin API requests. MAS account administration is likewise performed on the host,
as described in the [authentication README](../matrix-authentication-service/README.md).

## Sign in

### Element on the web

1. Open `https://chat.` followed by the fleet's domain.
2. Start signing in. The packaged configuration already selects the fleet's homeserver and disables guest access and
   alternative homeserver URLs.
3. Continue in the browser to Kanidm. Use a passkey, or a password with its one-time code.
4. Return to Element. A first sign-in creates the Matrix account automatically; there is no separate Matrix
   registration step.

Element discovers MAS through Synapse's authentication metadata. The `.well-known/matrix/client` document also
publishes the MAS issuer and account-management address under both the stable and MSC discovery names.

### Element X and the desktop apps

1. Choose the fleet's Matrix server name, which is the value of `fleet.domain`. Clients that ask for an API address
   instead use `https://matrix.` followed by that domain.
2. Start signing in and continue to Kanidm in the browser.
3. Complete the passkey or password-plus-one-time-code sign-in and return to the app.

Element X uses native OIDC. Element's web and desktop apps can use MAS's Matrix compatibility endpoints; both routes
end at the same Kanidm sign-in and neither creates a Matrix password.

A service keeps its own session after signing in, so nobody needs to sign in to Kanidm daily. Removing a person from
`matrix-authentication-service-users` stops new authorizations but does not end sessions MAS has already issued. Use
the MAS lock and session-revocation procedures when access must stop immediately.

A lost password or passkey is reset in Kanidm, not in Synapse or MAS. Matrix has no password-reset procedure of its
own. Each person must separately keep their Matrix encryption recovery key.

The other sign-in exceptions do not provide a Matrix fallback: Vaultwarden keeps its master password, mail clients
use the mail server's app passwords, the required local Jellyfin and Home Assistant administrators keep their local
credentials, and Nextcloud's and Paperless' on-host administration remains separate. Matrix bots use dedicated access
tokens rather than a person's credentials.

## Server administrators and the Admin API

Kanidm's `matrix-authentication-service-admins` group records who should administer Matrix. MAS's default policy does
not automatically turn that group membership into Synapse's administrative token scope, so each administrator must
also be promoted in MAS after their first sign-in has created the account.

Run this on the MAS host, using the person's short Kanidm username rather than their full Matrix ID:

```sh
mas_admin=(
  sudo -u matrix-authentication-service
  mas-cli
  --config /run/matrix-authentication-service/config.yaml
  manage
)

"${mas_admin[@]}" promote-admin '<kanidm-short-name>'
```

There is no automatic first administrator. Later administrators are promoted the same way. Promotion lets the person
request administrative access; it does not rewrite existing sessions. Under MAS, Synapse checks for the
`urn:synapse:admin:*` scope in the access token rather than the old database administrator flag. Consequently,
setting `admin: true` through Synapse's user API is not a substitute for MAS promotion and an appropriately scoped
session.

Use an administrator access token carrying that scope for the Admin API examples below. Read it without putting it
in shell history, and unset it when finished:

```sh
admin_api=http://127.0.0.1:8008
read -r -s -p 'Matrix administrator access token: ' MATRIX_ADMIN_TOKEN
printf '\n'
```

The token authorizes every administrator action available to that session, including minting bot tokens. Do not write
it into a repository file or a command argument saved in history.

## State and backup

The Synapse service unit is `matrix-synapse.service`, running as `matrix-synapse:matrix-synapse`.

| State | Location | Backup and ownership |
|---|---|---|
| Synapse PostgreSQL database | `matrix-synapse` | Registered for a dump immediately before every nightly backup. The dump is `/var/backup/postgresql/matrix-synapse.sql.gz`. Restore the dump, not a raw copy of the PostgreSQL cluster. |
| MAS accounts, sessions and upstream links | `matrix-authentication-service` PostgreSQL database | Registered and dumped by the MAS module. Follow its README when restoring it. |
| Server signing key | `/var/lib/matrix-synapse/homeserver.signing.key` | Included in the nightly backup. It must be `matrix-synapse:matrix-synapse`, mode `0600`; service start-up fixes that ownership and mode. |
| Uploaded files | `/var/lib/matrix-synapse/media_store` | Included in the nightly backup. The directory is `matrix-synapse:matrix-synapse`, mode `0700`. |
| Other files under `/var/lib/matrix-synapse` | Not backed up as a whole directory | The state directory itself is `matrix-synapse:matrix-synapse`, mode `0700`. Only the signing key and media store above are backed up from it. |
| MAS encryption secret and signing key | Agenix files described in the MAS README | Restore their deployed values before starting MAS. Never replace the encryption secret during a database restore. |
| MAS–Synapse shared secret | `shared/matrix-authentication-synapse.age` in the fleet's secrets directory | The repository carries its encrypted form. MAS and Synapse read separate local agenix declarations of the same file. |
| Web certificates | Managed by the web configuration | Not backed up; issue them again. |
| Call server | No persistent call state | Nothing to restore. |
| People's encryption recovery keys | Held by each person, not recoverable by an administrator | Neither the database backup nor the signing-key backup lets an administrator decrypt someone's history. |

The Synapse signing key is generated state, not an agenix secret. Do not add it to the MAS–Synapse shared-secret file.

## Restore Matrix

Use the [backup restore procedure](../restic-backup/README.md) to select a snapshot by a date before the loss and restore
into staging. Never substitute `latest`. The [database procedure](../postgresql/README.md) supplies the general
database lifecycle; the commands below are its Matrix-specific application. Restore MAS's database and permanent
secrets with the [MAS restore procedure](../matrix-authentication-service/README.md) as part of the same recovery.

**The Synapse signing key and database must be in place before Synapse first starts.** If the key file is absent, the
module's pre-start generation and Synapse itself can create a new server identity. Merely noticing and replacing that
key later does not undo a start with the wrong identity.

On a replacement installation, mask both units before activating a configuration that includes chat, so activation
cannot start them prematurely:

```sh
sudo systemctl mask --runtime \
  matrix-synapse.service \
  matrix-authentication-service.service
```

For an existing installation, stopping the units is sufficient until the final start below.

1. Choose the snapshot and restore the Matrix inputs into staging:

   ```sh
   restic-nightly snapshots
   read -r -p 'Snapshot ID from before the loss: ' snapshot
   staging=$(mktemp -d)

   restic-nightly restore "$snapshot" \
     --target "$staging" \
     --include /var/lib/matrix-synapse/homeserver.signing.key \
     --include /var/lib/matrix-synapse/media_store \
     --include /var/backup/postgresql/matrix-synapse.sql.gz \
     --include /var/backup/postgresql/matrix-authentication-service.sql.gz
   ```

   Inspect the staged files before proceeding.

2. Stop Synapse and MAS, then put Synapse's files back with their restored numeric ownership, modes and ACLs:

   ```sh
   sudo systemctl stop \
     matrix-authentication-service.service \
     matrix-synapse.service

   sudo install -d -o matrix-synapse -g matrix-synapse -m 0700 \
     /var/lib/matrix-synapse/media_store
   sudo cp -a \
     "$staging/var/lib/matrix-synapse/homeserver.signing.key" \
     /var/lib/matrix-synapse/homeserver.signing.key
   sudo cp -a \
     "$staging/var/lib/matrix-synapse/media_store/." \
     /var/lib/matrix-synapse/media_store/
   sudo cp -a \
     "$staging/var/backup/postgresql/matrix-synapse.sql.gz" \
     /var/backup/postgresql/matrix-synapse.sql.gz
   ```

3. Leave PostgreSQL running, but keep Synapse, MAS and every other writer to the Synapse database stopped. Replace the
   registered database with the restored plain-SQL dump:

   ```sh
   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres \
     --set=database=matrix-synapse \
     --command='DROP DATABASE :"database" WITH (FORCE);'

   sudo -u postgres sh -c \
     'set -o pipefail; gunzip -c "$1" | psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres' \
     sh /var/backup/postgresql/matrix-synapse.sql.gz

   sudo systemctl restart postgresql-setup.service
   ```

   Do not use `pg_restore`. Restarting `postgresql-setup.service` reapplies the registered database's ownership and
   connection restrictions without restarting PostgreSQL. Restore MAS's dump and secrets now if they have not already
   been restored.

4. With both application services still stopped, inspect the restored rows and export the public half of the restored
   Synapse signing key. Run the package evaluation from a checkout matching this host's deployed configuration:

   ```sh
   sudo -u postgres psql --dbname matrix-synapse \
     --command 'SELECT count(*) FROM users;'
   sudo -u postgres psql --dbname matrix-synapse \
     --command 'SELECT count(*) FROM rooms;'

   host=$(hostname)
   synapse_package=$(
     nix eval --raw \
       ".#nixosConfigurations.${host}.config.services.matrix-synapse.package.outPath"
   )
   sudo -u matrix-synapse \
     "${synapse_package}/bin/export_signing_key" \
     /var/lib/matrix-synapse/homeserver.signing.key
   ```

   Check that the user and room populations match the installation being recovered, that expected uploaded files are
   present, and that the exported `ed25519` key ID is the identity being restored. `server_keys_json` contains fetched
   servers' keys and is not evidence of this server's own identity.

5. Only after those checks pass, allow and start the services:

   ```sh
   sudo systemctl unmask \
     matrix-synapse.service \
     matrix-authentication-service.service
   sudo systemctl start \
     matrix-synapse.service \
     matrix-authentication-service.service
   ```

   Confirm that the running server publishes the same verification key:

   ```sh
   curl -fsS http://127.0.0.1:8008/_matrix/key/v2/server
   ```

   Its `server_name` must equal `fleet.domain`, and the applicable `verify_keys` entry must match the exported key ID
   and base64 public key. Then check an existing MAS session, a fresh Kanidm sign-in, room history, uploaded media and
   federation. Remove the staging directory only after those checks succeed. Reissue certificates through the normal
   web configuration.

## Add, lock and remove people's access

People join by signing in through Kanidm; an administrator adds them to `matrix-authentication-service-users` in
Kanidm. Do not create people through `PUT /_synapse/admin/v2/users/<user_id>`: Synapse refuses that creation path
while authentication is delegated to MAS.

Removing group membership is sufficient when existing sessions may live out their normal lifetime. To stop access
immediately, use the MAS procedures to lock the account and kill its sessions. MAS deactivation also invalidates
sessions and asks Synapse to make the account leave its rooms. Locking, unlocking, session revocation, deactivation
and reactivation are covered by the [MAS account procedures](../matrix-authentication-service/README.md).

There is no Synapse password reset or shared-secret registration recovery flow. If every administrator loses access,
restore Kanidm access first, sign the administrator in through MAS, and use the on-host MAS promotion command above.

## Encrypted-message recovery keys

Each person must keep their own recovery key somewhere available when every logged-in device is lost. It is separate
from Kanidm's credentials and from the server signing key.

In current Element desktop and web apps, open the profile avatar, then **All Settings → Encryption**. In the Backup
section:

- **Get recovery key** creates and displays a key when none has been set up;
- **Change recovery key** replaces it and creates a new server-side backup;
- **Restore from backup** uses the key to recover encrypted history on a session that needs it.

On mobile, open the profile and then **Encryption**; Android releases can instead place recovery under **Settings →
Security & Privacy → Encrypted Messages Recovery**.

After changing or resetting the key, store the new one and enter it into each client that needs full read access to
the new backup. Resetting a backup does not make history recoverable when the old key and every verified session are
gone.

If both the recovery key and every verified session are lost, the person must reset their digital identity. Previous
encrypted messages cannot be decrypted, other users can see that the identity was reset, and explicitly verified
contacts may need verification again. An administrator cannot bypass this with a database, media or signing-key
restore. Do not deactivate an account as an attempted recovery measure: deactivation can destroy the server-side
encryption material needed for recovery.

## Alert and agent-notices bots

The alerts bot and each person's agent-notices bot are separate, dedicated, non-admin accounts. Do not reuse a
person's account, another person's bot, an upkeep account or the alerts bot for approvals.

| Consumer | Secret below the fleet's secrets directory | Plaintext and readers |
|---|---|---|
| Server alerts | `shared/alert-bot.age` | Only the bot's bare access token: no JSON, field name or assignment. Every alerting host reads it and posts to the configured alerts room. |
| One person's notices and approvals | `<host>/agent-notice-<person>.age` | `DEVBOX_NOTIFY_HOMESERVER`, `DEVBOX_NOTIFY_TOKEN` and `DEVBOX_NOTIFY_ROOM` assignments. Only the host running that person's notice consumers reads it. |

Set `DEVBOX_NOTIFY_HOMESERVER` to `https://matrix.` followed by `fleet.domain`; it is a direct Client-Server API base
URL, not a server name for `.well-known` discovery. `MATRIX_TOKEN` and `MATRIX_ROOM` are accepted fallbacks, but new
or edited notices files use the `DEVBOX_NOTIFY_` assignments.

Each person has one unencrypted room shared by all their agents' notices and approvals, not a room per agent or run.
Invite only that person and their dedicated bot. The bot cannot invite itself, so the person or another account with
invite permission performs the invitation. No additional room power-level arrangement is required by the chat
configuration.

### Create a bot and issue its token

Choose a previously unused localpart and create the bot through MAS. This provisions the matching Synapse user without
a Matrix password:

```sh
read -r -p 'New bot localpart: ' bot_localpart
"${mas_admin[@]}" register-user "$bot_localpart" --no-admin
```

Do not use Synapse's v2 user-creation endpoint for this step; it is forbidden under MAS delegation.

Then have MAS issue its token. Synapse's own token and registration endpoints are switched off under MAS delegation:

```sh
"${mas_admin[@]}" issue-compatibility-token "$bot_localpart"
```

The printed access token is the value to put in the secret. It does not expire. The command also creates a device for
the bot and prints its ID. Invite the bot to its room before testing it.

Edit and deploy secret files through the fleet's secret-editing procedure. Never place a token directly in Nix
configuration.

### Rotate tokens without revoking their replacements

For the **shared alerts token**:

1. Mint the replacement and install it in `shared/alert-bot.age`.
2. Activate the updated secret on every alerting host. Alert jobs and `post-alert` read the token when they run, so
   oneshot alert units do not need restarting. Consumers that post through `post-alert` also obtain the new token on
   their next post.
3. Test every alerting host:

   ```sh
   sudo post-alert test
   ```

   Each successful command posts a test alert naming its host in the configured alerts room. Retry lasts about 90
   seconds before a failed command exits nonzero.
4. Revoke only the old token after every deployment and test succeeds.

For a **person's notices and approvals token**, finish or reject pending requests before changing the bot, device or
room, because an identity change resets the stored sync cursor. Then:

1. Mint and deploy the replacement in that person's `agent-notice-<person>.age` file and activate the host running the
   approval service.
2. Restart the credential-caching approval service there:

   ```sh
   sudo systemctl restart approval.service
   ```

   Activating without this restart leaves the old credential in use. Restarting without activating rereads the old
   plaintext. No approval unit or Synapse restart is needed on another host.
3. `site-sync` is timer-driven and reads its secret on each run. Restart any notices consumer residing in a devbox
   deliberately through its owning feature's procedure; a host switch does not restart devboxes.
4. Submit a registered approval request and reject it from the approver's own account. That verifies proposal delivery
   and reply routing without executing the requested command.
5. Revoke only the superseded token after the replacement passes that test.

The [alerts README](../matrix-alerts/README.md) and [approval README](../matrix-approval/README.md) describe those consumers in
more detail.

### Revoke one credential or the whole bot

If the old token's value is available, authenticate `POST /_matrix/client/v3/logout` on the public homeserver address
**with that old token**. This invalidates it and deletes its device without logging out the replacement. Synapse's
loopback listener does not answer this request; MAS does.

To revoke one device instead, use either:

```text
DELETE /_matrix/client/v3/devices/<device_id>
```

as the account itself, with User-Interactive Authentication, or:

```text
DELETE /_synapse/admin/v2/users/<user_id>/devices/<device_id>
```

as an administrator. Either invalidates access tokens associated with that device.

For a compromised bot whose every credential must be revoked, deactivate it through MAS and create a replacement with
an unused localpart:

```sh
"${mas_admin[@]}" lock-user "$bot_localpart" --deactivate
```

Do not rely on a fresh login, a broad `/logout/all`, or a nonexistent Matrix password reset for precise single-token
revocation.

## Rotate the MAS–Synapse shared secret

Replace the value in `shared/matrix-authentication-synapse.age` through the fleet's secrets procedure and activate
every host running MAS or Synapse. Both services read their copies only at startup, so restart them together after
the same new value is deployed:

```sh
sudo systemctl restart \
  matrix-synapse.service \
  matrix-authentication-service.service
```

Delegated authentication cannot authenticate requests while the two values differ. Existing accounts and sessions
survive the rotation. Do not replace MAS's separate encryption secret or signing key as part of this procedure.

## Rotate the server signing key

Rotate the signing key only deliberately; restoring a server calls for restoring its existing key, not replacing it.
Other servers must be able to fetch the old public key to verify events signed before the rotation. The new private
key belongs at the state path and the old public key belongs in `old_signing_keys` until its advertised expiry and the
key-cache window have passed.

From a checkout matching the importing host's deployed configuration:

1. Resolve the package, save the old key's public configuration entry, and generate a different key without
   overwriting the live file:

   ```sh
   host=$(hostname)
   synapse_package=$(
     nix eval --raw \
       ".#nixosConfigurations.${host}.config.services.matrix-synapse.package.outPath"
   )
   work_dir=$(mktemp -d)
   chmod 700 "$work_dir"
   expiry_ts=$(( $(date +%s) * 1000 + 86400000 ))

   "${synapse_package}/bin/export_signing_key" \
     -x --expiry-ts "$expiry_ts" \
     /var/lib/matrix-synapse/homeserver.signing.key \
     > "$work_dir/old-signing-key.yaml"

   "${synapse_package}/bin/generate_signing_key" \
     --output_file "$work_dir/homeserver.signing.key"
   ```

   `expiry_ts` is in milliseconds since the Unix epoch. The one-day interval above covers Synapse's default
   `key_refresh_interval`; upstream defines no separate fixed retention period.

2. Add the actual mapping from `old-signing-key.yaml` as `services.matrix-synapse.settings.old_signing_keys` in the
   fleet's configuration for that host. Its structure is a map keyed by `ed25519:<key-id>`, each value containing the
   base64 public `key` and integer `expired_ts`. Use the exported values, not a copied example. Keep this as a reviewed
   configuration change; the MAS–Synapse shared-secret file must not acquire signing-key entries.

3. Stop Synapse, install the new private key, and activate the configuration containing the old-key entry before
   starting it again:

   ```sh
   sudo systemctl stop matrix-synapse.service
   sudo install -o matrix-synapse -g matrix-synapse -m 0600 \
     "$work_dir/homeserver.signing.key" \
     /var/lib/matrix-synapse/homeserver.signing.key
   ```

   The configuration switch performs the required restart. If starting manually instead, activate the old-key
   configuration first. Synapse reads these key settings only at start-up.

4. Check `GET /_matrix/key/v2/server` on loopback. The new key must be in `verify_keys`, and the old public key must be
   in `old_verify_keys` with the chosen expiry. Test federation and the clients' ability to read pre-rotation events.

5. Keep the `old_signing_keys` entry at least until its `expired_ts` has passed and other servers' one-day key
   responses can have refreshed. Only then remove it through another configuration change and restart Synapse. Remove
   the temporary work directory after verification.

If an old private key is lost, its public half can still be recovered from a trusted server's
`/_matrix/key/v2/query` response for publication as an old key. If the old public key is not published anywhere other
servers can obtain it, they can reject historical events signed with that key. A newly generated key with a new ID
does not make those old signatures verifiable.
