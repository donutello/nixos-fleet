# Atuin server

Importing this module runs Atuin's server behind the web proxy, with public registration disabled. It uses the
registered `atuin` PostgreSQL database and its same-named role over the local peer-authenticated socket.

Accounts are administered interactively on the server. No administrator password, session token or encryption key
belongs in the configuration. Run server administration from an admin workstation, through an administrative login,
rather than from a devbox or an agent session.

## State and retention

The database is the server's only persistent state. `atuin.service` has a dynamic user and a runtime-only
`/run/atuin`; the example `server.toml` written there is not persistent configuration or service data. There is no
`/var/lib/atuin` to back up.

The registered database is dumped immediately before the nightly backup as
`/var/backup/postgresql/atuin.sql.gz`. The dump contains accounts, password hashes, session tokens and every synced
record. Client data directories and client encryption keys are not part of the server backup.

The server retains:

| Object | State |
|---|---|
| Accounts | Username, email address and an Argon2id password hash. |
| Sessions | One bearer token per account, shared by all of its logged-in clients. Tokens have no server-side expiry. |
| Synced records | Append-only rows in `store`, including history, deletion records and other synchronized record types. |

Record bodies, including shell commands and saved scripts, are encrypted on the client. The server stores the
encrypted body and a wrapped content-encryption key, but never possesses the account's encryption key. Packfile
manifests are the exception: they describe record ranges, contain no record secrets and are stored without
encryption.

The server can read record metadata: record and client IDs, the per-machine host UUID, record index and timestamp,
client version, record tag, creation time and owning user ID. Anyone handling a database dump should treat both that
metadata and the session tokens as sensitive.

There is no automatic age or count expiry for stored records. At the packaged server version,
`services.atuin.maxHistoryLength` is exported by the NixOS module but ignored by Atuin; it neither limits nor prunes
stored history. Request-size limits are not retention controls.

Deleting a history entry on a client appends an encrypted deletion record. The original record and its deletion
record both remain on the server, and the deletion propagates to other clients. Clearing local history works the
same way. No separate Atuin purge or vacuum operation is needed or available for ordinary entry deletion. Removing
record rows requires replacing the whole remote store or deleting the account; neither is routine retention
maintenance.

The legacy `history` table may remain in the database schema, but the current server has no history endpoint.
Current synchronization uses `store`.

## Running account-administration commands

Run these commands on the Atuin host while `atuin.service` is active. The service's dynamic user supplies the
operating-system identity required for PostgreSQL peer authentication. The admin binary otherwise would not inherit
the service's database environment.

The following derives the exact packaged binary from the running unit and defines a shell helper for this
administrative session:

```sh
atuin_server=$(
  systemctl cat atuin.service |
    sed -n 's|^ExecStart=\(.*/bin/atuin-server\) start$|\1|p' |
    head -n1
)
test -x "$atuin_server"

atuin_admin() {
  sudo -u atuin env \
    ATUIN_CONFIG_DIR=/run/atuin \
    ATUIN_DB_URI='postgresql:///atuin?host=/run/postgresql&user=atuin' \
    "$atuin_server" admin "$@"
}
```

These commands use the existing peer-authenticated database role. They need no Atuin administrator account and no
additional secret. Do not temporarily enable public registration to administer users.

## Accounts

### List and inspect accounts

Atuin has no account-listing admin subcommand. Read the account table through the local PostgreSQL socket:

```sh
sudo -u postgres psql --no-psqlrc --dbname atuin \
  --command='SELECT id, username, email FROM users ORDER BY username;'
```

To inspect how many encrypted records an account has stored:

```sh
read -rp 'Atuin username: ' account
sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname atuin \
  --set=account="$account" \
  <<<"SELECT count(*) AS records FROM store WHERE user_id = (SELECT id FROM users WHERE username = :'account');"
```

This count includes deletion records and other synchronized record types, not just visible shell-history entries.

### Create an account

A username may contain ASCII letters, digits and hyphens. An email address is required:

```sh
read -rp 'New Atuin username: ' account
read -rp 'New account email address: ' email
atuin_admin user create --email "$email" "$account"
unset email
```

The command prompts twice for the initial password. When standard input is not a terminal, it instead reads the
password from the first input line; prefer the interactive prompt so the password stays out of shell history and
command output.

Creation also creates the account's initial server session. Give the username and initial password to the person
through a private channel. The person supplies the encryption key separately through their first client, as described
below.

### Replace a password

A signed-in user who knows the current password can change it without administrator involvement:

```sh
atuin account change-password
```

Atuin prompts for the current and new passwords when their flags are omitted. This changes only the password: the
encryption key is unaffected, and every existing client session remains valid.

An administrator can replace a forgotten password without knowing the old one:

```sh
atuin_admin user set-password "$account"
```

The administrator must supply the new password at the prompts, so this procedure cannot keep it unknown to the
administrator. Send it privately and have the user replace it through their own client where appropriate.

After a password replacement, a logged-out client logs in again with:

```sh
atuin login -u "$account"
```

The existing local key file can answer the encryption-key prompt. Already logged-in clients do not need to log in
again merely because the password changed.

### Revoke every server session

Changing a password does not revoke a session, and `atuin logout` removes only a client's local copy of the token.
Atuin has no session-revocation admin command. Because every client uses the account's one session row, revoking all
sessions requires replacing that row directly.

If a password was exposed, change it **before** running this procedure; otherwise someone who still knows it can log
in and obtain the replacement token.

Select the account and generate a fresh token without printing it:

```sh
read -rp 'Atuin username whose sessions must be revoked: ' account
session_token=$(openssl rand -hex 24)
```

Replace the session atomically:

```sh
sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname atuin \
  --set=account="$account" \
  --set=token="$session_token" <<'SQL'
BEGIN;
DELETE FROM sessions
WHERE user_id = (SELECT id FROM users WHERE username = :'account');
INSERT INTO sessions (user_id, token)
SELECT id, :'token' FROM users WHERE username = :'account';
COMMIT;
SQL
unset session_token
```

The replacement row is required: Atuin login returns the account's existing session and does not mint one when the
row is absent. The old token stops working when the transaction commits; no server restart is needed.

Every client must now log in again with `atuin login -u "$account"`. Each receives the same new server token. A
client's local history and encryption key remain intact.

### Remove an account

An administrator does not need the user's password:

```sh
atuin_admin user delete "$account"
```

The command asks for confirmation; non-interactive use requires `--yes`. Deletion is irreversible and removes, in one
transaction:

- the account row;
- every session token;
- every synced record, including encrypted history and deletion records;
- any rows in the legacy history table.

It does not erase shell history or key files on the person's machines. Run `atuin logout` on those clients when their
local session state should also be removed. Server data deleted by this operation can return only from a database
backup or from clients that still hold and are able to synchronize the records.

## Client login and encryption keys

Set the client's `sync_address` persistently to the Atuin virtual host's HTTPS origin. For the commands in this
section, the environment variable is equivalent:

```sh
read -rp 'Atuin server HTTPS origin: ' atuin_origin
export ATUIN_SYNC_ADDRESS="$atuin_origin"
```

Use the server origin without adding an API route. A trailing slash is accepted and does not change the resulting
requests.

Keep passwords and keys out of command-line arguments and shell history. Omitting their flags makes Atuin prompt for
them.

### First client for a new account

Atuin login requires an existing client key. For a new account with no synchronized records and a machine that has no
Atuin key yet, ordinary local use can create one. One explicit way is:

```sh
atuin import auto
atuin login -u "$account"
```

Enter the account password. At the encryption-key prompt, leave the answer blank to use the key file created by the
first command. If the machine already has the account's key file, skip `atuin import auto`.

A separate initial synchronization is not required because automatic synchronization is enabled by default. Run it
manually when immediate verification is wanted:

```sh
atuin status
atuin sync
```

### Additional clients

On a client that already has the key, display its BIP39 mnemonic in a private shell:

```sh
atuin key
```

`atuin key --base64` displays the alternative base64 encoding. Store the key in a suitable password manager or other
private recovery location; anyone holding it can decrypt the account's synchronized records.

On the additional machine, run:

```sh
atuin login -u "$account"
```

Enter the account password and the key obtained from the existing client. If the account's key file is already
present, a blank key answer uses that file instead.

After logout or credential replacement, log in with the same command. Logout itself is only:

```sh
atuin logout
```

It deletes the local session credential and leaves local history and the encryption key untouched. It does not revoke
the token on the server; use the server-session procedure when a credential is exposed.

### Key storage, loss and rotation

By default the key is the `key` file in Atuin's data directory, normally `~/.atuin/data/key`; the client's `key_path`
setting can change that location. The server cannot recover it. If every copy is lost, records encrypted under it are
unreadable, including those in a database backup. A still-working client with the key is the remaining way to export
it.

Key rotation is not transparent. `atuin store rekey` re-encrypts the entire local record store and replaces the local
key file; supplying no key generates one. Save the replacement key securely and distribute it privately to every
other client before those clients need to read newly synchronized records.

Rekeying does not rewrite records already on the server. Replacing the remote store requires the destructive
`atuin store push --force`, which clears the remote store before uploading the local one. Do not use that command as
routine login, synchronization or recovery.

### Verify authentication and synchronization

`atuin status` contacts the server's authenticated identity endpoint. Exit status zero proves that the server accepts
the locally stored token, but its displayed last-sync information is local bookkeeping, not proof of a completed
sync.

`atuin sync` performs both upload and download. Require exit status zero and a successful `sync-complete` event; its
upload and download counts show what moved. A wrong encryption key or a failed request makes the command fail.
`atuin store status` and `atuin doctor` are useful diagnostics, but their local counts and timestamps do not replace
these two checks.

## Restore the database

Use the fleet's common restore procedure to choose a snapshot by a date **before** the loss and to restore
`/var/backup/postgresql/atuin.sql.gz`. Never select merely the latest snapshot. The repository procedure also covers
reaching the off-site repository by fixed address when DNS is unavailable.

Atuin has no additional state folders to restore.

1. On the Atuin host, stop the server and leave PostgreSQL running:

   ```sh
   sudo systemctl stop atuin.service
   ```

2. Check version compatibility before loading the dump or running any Atuin admin command. Both the server and its
   admin commands run compiled-in database migrations when they connect.

   A dump from an older Atuin version is suitable: startup applies pending migrations. Use a server package at least
   as new as the one that made the dump. An older binary refuses a database containing applied migrations it does not
   know; running an older admin command can trigger the same failure.

3. Replace the database. The dump is a gzip-compressed plain SQL script made with `pg_dump -C`, so the existing
   database must be dropped first. `FORCE` closes connections left by any remaining writers:

   ```sh
   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres \
     --command='DROP DATABASE atuin WITH (FORCE);'

   sudo -u postgres sh -c \
     'set -o pipefail; gunzip -c /var/backup/postgresql/atuin.sql.gz | psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres'
   ```

   Do not use `pg_restore`.

4. Reapply the managed database ownership, role clauses and connection restrictions:

   ```sh
   sudo systemctl restart postgresql-setup.service
   ```

5. Start Atuin. Startup checks and applies migrations:

   ```sh
   sudo systemctl start atuin.service
   systemctl is-active atuin.service
   journalctl -u atuin.service -n 100 --no-pager
   ```

6. On a client, verify live authentication and then synchronize:

   ```sh
   atuin status
   atuin sync
   ```

A restore reverts accounts, password hashes and session tokens to their snapshot state. Accounts created after the
snapshot must be created again manually, and their clients must log in again. An account deliberately deleted after
the snapshot reappears and must be deleted again if that removal is still intended.

Session validity is only a token lookup, with no independent revocation list. Consequently, restoring a snapshot can
make an old session token valid again. If a password or token was replaced after the snapshot, repeat the required
password and session-revocation procedures after the restore rather than assuming the later revocation survived.

### Reconcile clients after a server rollback

Clients that retained their local record stores hold records written after the snapshot. On every client, after
authentication succeeds, run:

```sh
atuin sync
atuin sync
```

The first run uploads each locally retained range missing from the server and downloads anything the client lacks.
The second run must exit successfully and report zero uploads. Automatic synchronization would eventually perform
the same repair, but the two manual runs provide an explicit completion check.

Do not use `atuin sync --force` for this recovery: the packaged client accepts the flag but does not change its sync
behaviour. Do not substitute `atuin store push --force` or `atuin store pull --force`; those commands deliberately
wipe the remote or local store.

Deletion records are synchronized records too, so intact clients re-upload them along with newer history. A
server-only rollback therefore does not by itself resurrect entries deleted after the snapshot. Avoid restoring
client record stores from older backups during this reconciliation: reinitializing an old client store against a
newer local history database can record deleted entries again and upload them as new records.
