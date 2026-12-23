# Databases

Importing this module manages one PostgreSQL cluster on the host. A service registers each database it needs in
`homelab.database.databases`; the database and its same-named owning login role are then created automatically. The
service connects as its own Unix user over the local peer-authenticated socket.

A host that sets `homelab.database.externalAccess = true` additionally accepts personal logins over TLS. That host
must also import and configure the web module, which supplies nginx and the common ACME settings.

## State and backups

- With PostgreSQL 18 and the module's default `dataDir`, the live cluster is `/var/lib/postgresql/18`. The directory's
  final component follows the package's major version. Service recovery uses database dumps, not a raw copy of this
  directory.
- Registered service databases are dumped immediately before the nightly backup that carries them. Only names in
  `homelab.database.databases` receive dump units or enter the nightly database dumps.
- Dumps live in `/var/backup/postgresql`. For a registered database, the current file is its name followed by
  `.sql.gz`, the preceding dump has an additional `.prev` suffix, and an unfinished dump has an `.in-progress` suffix.
  The directory is mode 0700 and owned by `postgres`; dump files are mode 0600 and owned by `postgres`.
- A database created by hand through a personal role is not registered implicitly. It receives no dump unit and is
  excluded from the nightly database dumps, even though it resides in the same cluster. Its owner is responsible for
  dumping and restoring it.
- On an external-access host, `/var/lib/database-tls` holds PostgreSQL's copies of the web certificate and private
  key. They are copied again before PostgreSQL starts and whenever a renewal installs a changed certificate.
  PostgreSQL is then reloaded, not restarted. Certificates are not backed up.

Removing a name from `homelab.database.databases` does not drop its database or role, and removing
`ensureDBOwnership` does not revoke ownership already granted. Removing a person from `fleet.people`, or disabling
external access, likewise leaves that person's existing role and databases in the cluster. After confirming that the
state and access are no longer needed, remove those database objects manually as the `postgres` superuser.

### Making a dump on demand

There are no backup timers in this module: the backup sender starts each dump unit at the required point in its run.
To make an additional consistent dump while PostgreSQL and the database's clients are running:

```sh
read -r -p 'Registered service database: ' database
sudo systemctl start "postgresqlBackup-${database}.service"
```

The unit runs `pg_dump -C` and gzip as `postgres`. Its output is a plain-text SQL script, not a `pg_restore` archive.
A successful run atomically replaces the current `.sql.gz` file and preserves the preceding one as `.prev.sql.gz`.
Do not make a new dump merely to inspect a damaged database if that would overwrite the dump needed for recovery.

## Restoring a registered service database

1. Choose the off-site snapshot by a date before the loss, never merely the latest snapshot. Restore the service's
   folders and the chosen database dump using the fleet's root restore procedure.
2. Stop the owning service and every other writer, but leave PostgreSQL running. Select the registered database and
   the restored dump:

   ```sh
   read -r -p 'Registered service database to replace: ' database
   dump="/var/backup/postgresql/${database}.sql.gz"
   ```

3. The dump contains `CREATE DATABASE` without `--clean`, so an existing database with that name must be removed
   first. `FORCE` closes any connections left after stopping the writers:

   ```sh
   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres \
     --set=database="$database" \
     --command='DROP DATABASE :"database" WITH (FORCE);'
   ```

4. Feed the script to `psql`, connected initially to the `postgres` maintenance database. The script creates the
   database and reconnects to it. Do not use `pg_restore`:

   ```sh
   sudo -u postgres sh -c \
     'set -o pipefail; gunzip -c "$1" | psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres' \
     sh "$dump"
   ```

   Running as the `postgres` superuser allows the dump to restore object ownership. Database-level grants and revokes
   are also present in the dump as they were when it was made.

5. Reapply the module's ownership, role clauses and database-level connection restrictions without stopping
   PostgreSQL:

   ```sh
   sudo systemctl restart postgresql-setup.service
   ```

   In particular, this reapplies `REVOKE CONNECT ... FROM PUBLIC` to every registered service database. On an
   external-access host it also reapplies every personal role password from its current secret file.

6. Inspect the restored data, for example with `sudo -u postgres psql --dbname "$database"` and the service's own
   read-only checks. Once the expected data is present, start the owning service and verify it end to end.

These database steps use the local socket and continue to work with DNS unavailable. Reaching the off-site restic
repository by address is part of the fleet's root restore procedure.

## Personal project databases

An external-access host has one login role for each person listed in `fleet.people`. Each role may create databases
for one-off projects; none is a superuser, may create roles, or receives access to the services' databases. No
personal database is created automatically. Hosts without external access have no personal roles and accept no
database logins from outside.

The database service name is `db` below `fleet.domain`. Select that name and the personal role, then connect to the
`postgres` maintenance database:

```sh
read -r -p 'Database service DNS name: ' database_host
read -r -p 'Personal database role: ' database_role
psql "host=${database_host} port=5432 dbname=postgres user=${database_role} sslmode=verify-full sslrootcert=system channel_binding=require"
```

`sslrootcert=system` uses the client's system CA store, so no per-user `root.crt` is needed for the publicly trusted
certificate. `verify-full` also checks the server name, and channel binding is compatible with the server's TLS-only
SCRAM authentication. Unless another password source such as `.pgpass` exists, `psql` prompts for the password; do
not put it on the command line.

Issue `CREATE DATABASE` in that session for each project database needed, then reconnect with `dbname` set to the new
database. The creating role owns it. Creating it does not add it to the service registry, create a
`postgresqlBackup` unit or include it in the nightly dumps; the owner must arrange its backups and any restore.

### Rotating a personal role password

Generate a fresh random password and deploy it in the using host's `postgres-<person>.age` secret, following the
fleet's normal secret-editing procedure. There is one file per personal role.

Each file contains only the bare role password, independently generated for that role. It is not a SCRAM verifier and
must have no prefix or trailing newline: the entire file becomes the password.

A deployed secret does not restart its consumer. On the external-access host, apply the files without restarting
PostgreSQL:

```sh
sudo systemctl restart postgresql-setup.service
```

This reruns `ALTER ROLE ... PASSWORD` for every personal role using the current files. Verify a new connection with
the connection command above before considering the rotation complete.

## Upgrading PostgreSQL's major version

### Version reports

The package remains `pkgs.postgresql_18` while Nextcloud's supported range ends at 18. The `pinned:` comment on the
package line names the page that lists newer PostgreSQL versions. The weekly version proposal therefore **reports** a
new database major and the manual work it requires; it does not bump the package or migrate any data. A person may
propose the package change separately, after the services support it and the clusters have been migrated as below.

NixOS has no PostgreSQL major-upgrade option or helper. Its default data directory for `pkgs.postgresql_19` is
`/var/lib/postgresql/19`. If a host switches to that package before migration, the module merely runs `initdb` when
that directory lacks `PG_VERSION`, producing a new empty cluster. It does not copy the old cluster, and it never
overwrites or deletes the old one. An early switch is therefore not an upgrade and can make services start against
empty databases.

### Migrating a cluster from 18 to 19

Prepare a candidate configuration using `pkgs.postgresql_19`, but do not activate it on a host before that host's
migration finishes. The package line is shared by this module's importers: keep the candidate away from unattended
updates until every importer has been migrated and activated on it.

Perform these steps on one importing server at a time:

1. Confirm that every service supports the new major. Make fresh registered-database dumps and confirm that the
   nightly backup is restorable. Owners of hand-created project databases remain responsible for their own backups.
   Ensure there is enough free space for a second cluster; this procedure deliberately uses copy mode.
2. If the old cluster uses extensions with shared libraries, install versions compatible with the new server in the
   new package before continuing. `pg_upgrade` carries their SQL definitions, so do not run `CREATE EXTENSION` again
   afterwards. Copy any custom full-text-search dictionaries, synonym files, thesauruses or stop-word files to the
   new installation.
3. From a checkout of the host's currently deployed PostgreSQL 18 configuration, realise the old and new packages and
   set the paths used by the upgrade:

   ```sh
   host=$(hostname)
   old_package=$(nix eval --raw ".#nixosConfigurations.${host}.config.services.postgresql.finalPackage.outPath")
   new_package=$(nix eval --raw ".#nixosConfigurations.${host}.pkgs.postgresql_19.outPath")
   nix-store --realise "$old_package" "$new_package"

   old_bin="${old_package}/bin"
   new_bin="${new_package}/bin"
   old_data=/var/lib/postgresql/18
   new_data=/var/lib/postgresql/19
   ```

   If extensions require a wrapped package, obtain `new_package` from the candidate configuration's matching
   `finalPackage` instead of using an extension-less package.

4. Confirm that the old cluster exists and that no cluster already occupies the new path. If the second test fails,
   determine whether that cluster contains data; never delete it blindly:

   ```sh
   test -f "${old_data}/PG_VERSION"
   test ! -e "${new_data}/PG_VERSION"
   ```

5. Initialise the new cluster without starting it. These are the configuration's `initdbArgs`; if the old
   cluster was created with other flags, use compatible flags instead. Locale, encoding, data-checksum and other
   cluster settings must remain compatible:

   ```sh
   sudo -u postgres "$new_bin/initdb" -U postgres --encoding=UTF8 --locale=C --pgdata="$new_data"
   work_dir=$(sudo -u postgres mktemp -d /var/lib/postgresql/upgrade.XXXXXX)
   ```

6. Stop every local service that writes to the cluster and prevent it from restarting. On an external-access host,
   also have personal role users disconnect. Then stop the old server. Both clusters must be stopped, with no clients
   accessing either:

   ```sh
   sudo systemctl stop postgresql.service
   ```

7. Run the new major's `pg_upgrade` as `postgres`, first in check mode and then for the migration. This helper enters
   the private working directory as `postgres` before starting the tool:

   ```sh
   run_pg_upgrade() {
     sudo -u postgres sh -c 'cd "$1" && shift && exec "$@"' sh "$work_dir" \
       "$new_bin/pg_upgrade" \
       --old-datadir="$old_data" \
       --new-datadir="$new_data" \
       --old-bindir="$old_bin" \
       --new-bindir="$new_bin" \
       --socketdir="$work_dir" \
       "$@"
   }

   run_pg_upgrade --check
   run_pg_upgrade
   ```

   The working directory is writable by `postgres` and receives the generated files. During the upgrade,
   `pg_upgrade` uses its own port, 50432 by default, and the private socket directory rather than the public database
   port. Its checks include cluster compatibility. Only upgrade a cluster whose source superusers are trusted.

   Do not add `--link` or `--swap`. Copy mode leaves the old cluster intact instead of destructively modifying it.

8. After a successful migration, activate the candidate PostgreSQL 19 configuration on that host before allowing any
   writer to resume. The module sees `PG_VERSION` in `/var/lib/postgresql/19`, so it does not initialise another
   cluster. Keep the old server stopped to prevent writes splitting between the two clusters.
9. Read `pg_upgrade`'s output and run every generated post-upgrade SQL script it requests, using the new `psql` as
   `postgres` and the `psql --username=postgres --file=... postgres` form shown by the tool. The scripts may run in
   any order. Do not run the old-cluster removal script yet. Then regenerate the statistics that were not transferred:

   ```sh
   sudo -u postgres "$new_bin/vacuumdb" --all --analyze-in-stages --missing-stats-only
   sudo -u postgres "$new_bin/vacuumdb" --all --analyze-only
   ```

10. Verify every service database and the services themselves. On an external-access host, also verify every personal
    TLS login. Restart the writers, make fresh dumps and confirm the next nightly backup. A whole-cluster upgrade also
    carries hand-created project databases; it does not change their exclusion from nightly dumps.
11. Only after the new cluster has passed those checks and a good backup exists, remove the old cluster using the
    deletion script named by `pg_upgrade`. If user-defined tablespaces reside inside the old data directory, that
    script cannot remove everything automatically; inspect and remove the remaining state explicitly. Nothing in the
    module performs this cleanup.

Repeat the migration and candidate activation on every other importer before allowing the shared package change to
reach unattended updates.
