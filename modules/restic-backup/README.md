# Backup

Each importing host sends its declared state every night to the receiving host named by its required
`homelab.backup.peer` setting. It also runs a receiving repository at `/var/lib/restic`; nginx publishes that
repository's append-only REST server under `backup-` plus the local host name and `fleet.domain`. The sender derives
the corresponding outgoing name from its peer. Set `peer` on every importing host: it has no default.

A sender can add snapshots and manage locks, but cannot delete or change existing history. Only the receiving host
prunes its local repository.

Service modules register their own state with `homelab.backup.folders`. The backup also contains the declared SSH
host keys, `/etc/ssh/agenix_ed25519`, and the PostgreSQL dump directory when service databases are registered. Each
registered database is dumped immediately before the nightly backup. Databases created by hand through a personal
PostgreSQL role are not registered service databases and are not included.

Each service's README names its state, database and unit, and any restoration steps particular to that service.

## Jobs and inspection

| Job | Service and timer | Schedule | What it does |
|---|---|---|---|
| Send and check | `restic-backups-nightly` | 03:00, delayed randomly by up to one hour; a missed run catches up at the next start | Runs preparation and database dumps, sends the snapshot, then checks repository structure using the local cache |
| Prune the received copy | `restic-backups-retention` | Daily; a missed run catches up at the next start | Runs as `restic` and keeps 7 daily, 4 weekly and 1 monthly snapshots |

A failed backup or check fails the nightly unit and produces an alert. A missing repository is also a failure: neither
job creates one automatically.

`restic-nightly` supplies the outgoing repository, its password and its REST credentials. Use it as root for outgoing
inspection and maintenance:

```sh
restic-nightly snapshots
restic-nightly check --with-cache --stuck-request-timeout=1m
systemctl start restic-backups-nightly.service
journalctl -u restic-backups-nightly.service
```

Run a prune through its unit, which has the correct repository user:

```sh
systemctl start restic-backups-retention.service
journalctl -u restic-backups-retention.service
```

There is no `restic-retention` wrapper. Do not run a local prune as root: pruning rewrites repository files, and
root-owned replacements would prevent the receiver from maintaining them.

## Secrets and receiving repositories

Create the secrets as directed by their entries in the fleet's `secrets/secrets.nix`:

- the receiver's `restic-htpasswd` is one bcrypt login line used by its sender;
- the receiver's `restic-password` is the bare password of its own repository;
- the sender's `restic-rest` contains only `RESTIC_REST_USERNAME` and `RESTIC_REST_PASSWORD` assignments for the
  receiver, not a repository URL.

The same repository-password file serves both ends. A receiver reads its own `restic-password`, while its sender
reads the receiver's file as `restic-peer-password`. Consequently, each `<host>/restic-password.age` must be
encrypted to that repository's receiver and every host that sends to it, in addition to the admins required by the
fleet's secrets rules. Local receiver commands use `/run/agenix/restic-password`; the sender's outgoing password is
at `/run/agenix/restic-peer-password`.

Keep every repository password in the fleet's shared password-manager logins as well. The admins' phone and desktop
clients must provide offline copies, so recovering a backup does not depend on the password server or either backup
host being reachable.

Create each receiving repository once, by hand, during installation. Run the following on each receiving host after
its configuration and secrets are installed. Deriving the executable from the retention unit avoids installing a
second restic or writing a store path that becomes stale.

```sh
restic_bin=$(
  systemctl cat restic-backups-retention.service |
    grep -m1 -o '/nix/store/[^ ]*/bin/restic'
)
sudo -u restic "$restic_bin" \
  -r /var/lib/restic \
  --password-file /run/agenix/restic-password \
  init
```

Running initialisation as `restic` leaves the whole repository writable by the receiver. The REST server may already
be running before this step, but requests fail until the repository exists.

After initialising the receivers, run `restic-nightly snapshots` on each sender. Against a new repository this checks
name resolution, TLS, the outgoing REST login and the repository password without creating a snapshot.

## Restore a service

Use one root shell for this procedure. The service's own README supplies its state paths, registered database name,
unit name and verification steps.

1. **If DNS is unavailable, temporarily map the receiver's backup name to its fixed address.** Take the address from
   the fleet's machine records. Keep the repository URL unchanged: its DNS name is still required for SNI and
   certificate verification. Do not use `--insecure-tls`.

   ```sh
   read -r -p 'Fixed address of the receiving host: ' receiver_address
   read -r -p 'Receiving host name (the sender homelab.backup.peer value): ' peer
   read -r -p 'Fleet domain: ' domain
   cp --remove-destination /etc/static/hosts /etc/hosts && chmod u+w /etc/hosts
   printf '%s %s\n' "$receiver_address" "backup-${peer}.${domain}" >> /etc/hosts
   ```

   The backup virtual host answers HTTPS on port 443 at that address. After the restore, `ln -sfn /etc/static/hosts /etc/hosts` puts the
   system's own file back.

2. **Choose the snapshot by its date.** List snapshots and select an ID from before the loss. Never substitute
   `latest`: it may already contain the damage.

   ```sh
   restic-nightly snapshots
   read -r -p 'Snapshot ID from before the loss: ' snapshot
   ```

3. **Restore only the service's paths into staging.** Use the original absolute paths stored in the snapshot, as
   shown by the service README or `restic-nightly ls`.

   ```sh
   staging=$(mktemp -d)
   restic-nightly ls "$snapshot"
   read -r -p 'Original absolute state path: ' state_path
   restic-nightly restore "$snapshot" \
     --target "$staging" \
     --include "$state_path"
   ```

   The restored tree retains its absolute path beneath `$staging`. For a service with several independent state
   paths, set `state_path` to each one and repeat the restore with the same target.

   For a registered PostgreSQL database, also restore that night's dump:

   ```sh
   read -r -p 'Registered database name: ' database
   restic-nightly restore "$snapshot" \
     --target "$staging" \
     --include "/var/backup/postgresql/$database.sql.gz"
   ```

   This is a gzip-compressed plain SQL script made by `pg_dump -C`, including database creation and ownership
   statements. It is not a `pg_restore` archive.

4. **Stop the service and put the data back.** Inspect the staged tree first, then stop the unit named by the service
   README. Copy the staged folders to their original absolute paths with `cp -a`, preserving the restored numeric
   ownership, modes and ACLs. For a database restore, also put the dump back at
   `/var/backup/postgresql/$database.sql.gz` with its ownership and mode preserved.

5. **Load a database dump when the service has one.** With the service stopped, drop the existing registered database
   and feed the script to `psql` connected to the `postgres` maintenance database:

   ```sh
   dump="/var/backup/postgresql/$database.sql.gz"

   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres \
     --set=database="$database" \
     --command='DROP DATABASE :"database" WITH (FORCE);'

   sudo -u postgres sh -c \
     'set -o pipefail; gunzip -c "$1" | psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres' \
     sh "$dump"
   ```

   The [database README](../postgresql/README.md) explains the dump and database lifecycle, including reapplying the
   managed ownership and connection restrictions. Do not use `pg_restore`.

6. **Verify before starting.** Check the service's expected files and database rows, then apply any additional steps
   in its README. Start the service only after those checks pass.

7. **Clean up.** Remove the temporary `/etc/hosts` mapping and, after the service has been verified, the staging
   directory.

If the outgoing repository-password secret is unavailable, recover the bare repository password from the shared
password-manager login and write it to a root-only temporary file. Set `recovered_password_file` to that file's path
and add

```sh
--password-file "$recovered_password_file"
```

to the `snapshots` and `restore` invocations. This overrides only the repository password; the wrapper still obtains
the REST login from `restic-rest`. Remove the temporary password file after the restore.

## Rotate credentials

The repository password and the REST login are separate credentials. Rotating one does not rotate the other.

### Repository password

Rotate a repository on its receiving host, locally and as the `restic` user. Do not run `key passwd` through the
sender's append-only REST login: adding the new key would be allowed, but deleting the old key would fail.

Generate a new long random password and put it in the shared password-manager login, ensuring an offline-capable
admin client has a copy. On the receiving host, create a temporary file containing only that new password, then run:

```sh
restic_bin=$(
  systemctl cat restic-backups-retention.service |
    grep -m1 -o '/nix/store/[^ ]*/bin/restic'
)
new_password_file=$(mktemp)
chmod 600 "$new_password_file"
```

After writing the new bare password to `$new_password_file`, make it readable by the repository user and rotate the
key:

```sh
chown restic:restic "$new_password_file"
chmod 0400 "$new_password_file"
sudo -u restic "$restic_bin" \
  -r /var/lib/restic \
  --password-file /run/agenix/restic-password \
  key passwd \
  --new-password-file "$new_password_file"
```

The command validates the new key and removes the old key ID, so the old repository password no longer works.
Replace the receiver's `restic-password` secret with the new bare password, preserving its receiver-and-sender
recipients, and switch both hosts so the sender's `restic-peer-password` is updated too. Verify with
`restic-nightly snapshots` on the sender, then remove `$new_password_file`.

### REST login

Follow the secret entries when replacing a REST password. The sender's `restic-rest` assignments must match the
single bcrypt `htpasswd -nbB` line in the receiver's `restic-htpasswd`; retain the corresponding username and keep
the repository URL out of the assignments.

The receiver checks the htpasswd file for changes while validating requests and reloads a changed file after at most
30 seconds, so replacing that file does not require a REST-server restart. Switch the sender to install its updated
environment file, then test with `restic-nightly snapshots`. Repeat the sender/receiver pair in each direction when
both logins are being rotated.
