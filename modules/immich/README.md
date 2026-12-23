# Photos

Immich stores people's original photos and videos, their generated previews and the account metadata behind the
`photos` service name below the fleet domain. Smart search and facial recognition run on the processor. Their models
are pinned, hash-verified and kept locally; the machine-learning service never downloads models when it starts. The
map and new-version check are disabled.

People sign in through Kanidm, with accounts created automatically at their first sign-in. Immich's password login
is disabled: there is no local administrator login or password fallback. Browser and mobile sessions belong to
Immich after sign-in, so people do not have to authenticate to Kanidm every day. API and command-line clients use a
person's own Immich API key instead.

nginx is the only web entrance. Uploads may be 32 GiB and stream through without proxy request buffering; a stalled
request body times out after ten minutes.

## State and backups

| State | Location | Backup and recovery |
|---|---|---|
| Originals, profile files and generated assets | `/mnt/bulk/immich` | The whole directory enters the nightly backup. Restore it together with the database from the same snapshot. |
| Accounts, albums, quotas, asset metadata, embeddings and faces | PostgreSQL database `immich` | Dumped immediately before the nightly backup as `/var/backup/postgresql/immich.sql.gz`. |
| Pending jobs and cache entries | Redis, under `/var/lib/redis-immich` | Not backed up. Redis recreates this state directory when it starts; see the restore procedure before discarding an old queue. |
| Smart-search and facial-recognition models | `/mnt/bulk/photos-models` | Not backed up. Fetch the pinned revisions again with `photos-models.service`. |

The media directory contains these storage folders:

- `upload/` and `library/`: original assets. Mobile uploads can pass through `upload/` before moving to `library/`.
- `profile/`: original profile images.
- `thumbs/`: generated asset previews and face thumbnails.
- `encoded-video/`: generated transcoded copies; the original videos remain in the library.
- `backups/`: Immich's own database-dump location. Those duplicate dumps are disabled, so Immich writes no new dumps
  there; the fleet's PostgreSQL dump is the one that enters the backup.

Only the original content in `upload/`, `library/` and `profile/` is irreplaceable. The backup nevertheless carries
the whole media directory so that an ordinary restore also brings back thumbnails, encoded videos and storage
markers.

## First start

A custom media location is not created by the Immich module. Create it with the service user's ownership before
starting Immich:

```sh
install -d -m 0700 -o immich -g immich /mnt/bulk/immich
```

Provision the pinned models, then start the services:

```sh
systemctl start photos-models.service
systemctl start redis-immich.service immich-machine-learning.service immich-server.service
```

The provisioning unit downloads into a staging directory, verifies all four model files against their configured
SHA-256 hashes, installs the model directories and writes the readiness marker for that pair of revisions. If it
fails, inspect `journalctl -u photos-models.service`, correct the download or pin problem and rerun it. Do not start
Immich against an incomplete model cache. Provisioning needs outside connectivity; ordinary starts do not.

Create people's accounts in Kanidm by hand and add each person allowed to use photos to `immich-users`. No Immich
account is created through a sign-up page. An administrator must also belong to `immich-users` so that Kanidm grants
the client its scopes.

Form the service URL from the fleet domain:

```sh
read -r -p 'Fleet domain: ' domain
photos_url="https://photos.${domain}"
```

Before publishing the service, open that URL in a logged-out browser and check that it leads to Kanidm, that a
person in `immich-users` can sign in, and that a person outside that group cannot. Set the new account's storage
quota promptly after its first sign-in; automatic registration does not choose a fleet-specific quota.

## Sign in on the web and in the apps

On the web, open the service URL. Immich starts the OAuth flow automatically and Kanidm asks for the person's
passkey, or their password and one-time code. Successful authentication returns to Immich and creates an Immich
session.

In the phone app, enter the same service URL and choose its OAuth sign-in action. The app opens Kanidm in the
browser; after authentication, the `app.immich:///oauth-callback` redirect returns to the app. Do not enter a
Kanidm password into an Immich password form.

At the first sign-in, Immich creates the account from the OAuth profile. Its storage label uses the short
`preferred_username`, not the security principal name. An existing Immich account with the profile's email address
and no OAuth identity is linked to that identity; an email address already linked to another OAuth identity makes
the sign-in fail rather than creating or adopting a second account.

While Kanidm is unavailable, nobody can begin a new OAuth sign-in. Existing Immich browser and mobile sessions keep
working for their own lifetime, and API keys remain independent credentials. There is no password fallback.

### Removing a person and ending sessions

Removing the person from `immich-users` prevents new sign-ins but does not end Immich sessions that are already
open. To end access immediately, open **Administration → Users** and disable the account through its deletion
action; the account is disabled immediately, although its library and associated data are retained for the deletion
delay described below. Choose immediate deletion only when the person's photos and other data must also be removed
now.

### Password login recovery

Immich's own command for reversing disabled password authentication is `immich-admin
enable-password-login`. Run it as the `immich` user with the server unit's database and generated-configuration
environment. While `immich-server.service` is running, this resolves the matching executable from the active unit
and supplies that environment:

```sh
server_exec="$(
  systemctl show immich-server.service --property=ExecStart --value |
    sed -n 's/^{ path=\([^ ]*\) ; .*/\1/p'
)"
sudo systemd-run --wait --pipe --uid=immich --gid=immich \
  --setenv=DB_URL='postgresql:///immich?host=/run/postgresql&port=5432' \
  --setenv=IMMICH_CONFIG_FILE=/run/immich/config.json \
  "${server_exec%/bin/server}/bin/immich-admin" enable-password-login
```

This module pins `passwordLogin.enabled` in the generated configuration file, and that value takes precedence over
the setting stored by the command. Consequently, an actual recovery also requires changing that configured value
and rebuilding; the command alone cannot override the file. Do not leave password authentication enabled as a
standing fallback.

## Accounts, quotas and shared albums

### API keys

Users manage API keys in their Account Settings. Give each key only the permissions its client needs, and copy a new
secret when it is displayed rather than storing it in shell history or a command line.

- **Rotate** replaces the key's secret. Update every client with the replacement secret.
- **Delete** revokes the key.
- Logging a CLI out removes its locally stored credentials; it is not a substitute for deleting a key that may have
  been disclosed.

After a possible account compromise, invalidate the user's logged-in devices through Account Settings and rotate or
delete affected API keys. Removing Kanidm access alone does not revoke either kind of Immich credential.

### Storage quotas

Edit a user and enter **Storage quota** in GiB. Make a deliberate choice for every account:

- Empty means unlimited and is the upstream default; leave it empty only when unlimited storage is intended.
- Once an account reaches its quota, Immich refuses further uploads.
- Choose a positive quota for an ordinary limited account rather than relying on undocumented special values.

### Sharing

Albums are shared between accounts on the same server. From an album's sharing control, grant each member one of
these roles:

- **Viewer:** read-only access.
- **Editor:** read-write access, including adding their own photos and videos.

Before removing a member, deleting an album or deleting an account, review shared contributions and separately
preserve anything the remaining members still need.

### Delete an account

Use the account's context menu under **Administration → Users**:

- The account is disabled immediately. Its library and associated data are removed after seven days by default.
- The delay can be changed under **Administration → Settings → User Settings**. The deletion job checks for pending
  deletions at midnight, and a changed delay takes effect at the next execution.
- Selecting **Queue user and assets for immediate deletion** removes the user and assets without the delay. This
  cannot be undone and the files cannot be recovered through Immich.

## Upload a directory with the official CLI

Use the `immich` executable from `pkgs.immich-cli` at the same nixpkgs pin as the server. Use each person's own
account so that ownership and quota are correct, and create a temporary API key whose permissions are restricted as
far as the upload flow permits.

The CLI accepts the server URL and key through environment variables. This avoids putting the key in process
arguments and avoids creating a persistent CLI credentials file:

```sh
read -r -p 'Fleet domain: ' domain
export IMMICH_INSTANCE_URL="https://photos.${domain}/api"
read -r -s -p 'Immich API key: ' IMMICH_API_KEY
printf '\n'
export IMMICH_API_KEY
```

Select the directory and inspect the planned upload before performing it:

```sh
read -r -p 'Absolute directory containing original photos and videos: ' source_directory
immich upload --dry-run --recursive "$source_directory"
immich upload --recursive "$source_directory"
unset IMMICH_API_KEY IMMICH_INSTANCE_URL
```

Upload the originals unmodified. There are no date or location options to set: the server reads embedded capture
dates and locations during metadata extraction. Its upload pipeline then generates thumbnails and builds smart
search and facial recognition.

By default the CLI hashes files before upload to avoid sending duplicates, and the server performs its own hash
deduplication as well. `--skip-hash` only skips the client-side performance optimization when the files are known
to be unique. Do not use `--delete-duplicates` during a migration: it deletes local files already present on the
server.

After verifying the upload, revoke the temporary key in Account Settings. If a separate `immich login` session was
used, also run `immich logout` to remove its local credentials.

On a new empty installation, faces and smart search are products of this processing, not data imported from an old
server. Recreate shared albums and their membership by hand after the assets are present.

## Restore the media and database together

Use the [root backup procedure](../restic-backup/README.md) and its database steps. Both parts must come from one snapshot
chosen by a date before the loss. Do not combine a newer media directory with an older database or restore only the
database into a differently populated library.

1. Follow the backup procedure through staging, using:
   - original state path `/mnt/bulk/immich`;
   - registered database name `immich`;
   - dump path `/var/backup/postgresql/immich.sql.gz`.
2. Stop every Immich writer while leaving PostgreSQL running:

   ```sh
   systemctl stop immich-server.service immich-machine-learning.service redis-immich.service
   ```

3. Replace the whole media directory from the staged tree rather than merging it into a newer library, preserving
   numeric ownership, modes and ACLs. Put the staged dump back at
   `/var/backup/postgresql/immich.sql.gz`, then load it with the backup procedure's PostgreSQL commands.
4. Discard the old Redis queue and cache so that queued work cannot refer to the replaced media and database. Redis
   recreates the directory with its declared ownership and mode when started:

   ```sh
   rm -rf /var/lib/redis-immich
   ```

   Pending queue entries are lost; submit any jobs still needed after the restored service has been checked.
5. Reapply Immich's extension and schema setup to the restored database before starting the server:

   ```sh
   systemctl restart postgresql-setup.service
   ```

6. If `/mnt/bulk/photos-models` is missing or incomplete, refill it as below. With unchanged model pins, this is only
   a refetch of the same verified files.
7. Verify that all expected media folders came back, including their `.immich` marker files, and that
   `/mnt/bulk/immich` is owned by `immich:immich` with mode `0700`. Immich's startup integrity checks create, read
   and overwrite those markers and require its storage folders to be readable and writable. Inspect the restored
   asset and account rows before continuing.
8. Start the services:

   ```sh
   systemctl start redis-immich.service
   systemctl start immich-machine-learning.service immich-server.service
   ```

9. Check the server and machine-learning logs and Immich's storage integrity results. Under **Administration → Job
   Queues**, run the **Missing** jobs for thumbnails and encoded videos if inspection shows gaps, and watch the logs
   while they run.

A same-snapshot restore already contains smart-search embeddings, detected faces, face assignments and named people
in its database. Do not rerun Smart Search, Face Detection or Facial Recognition merely because this restore was
performed. Full thumbnail or transcoding regeneration is needed only when those generated folders were deliberately
omitted, which is not how this service is backed up.

## Refill or upgrade the models

### Refetch the same pinned revisions

Refilling the cache after loss does not change any embeddings or face data. Start the provisioning unit and wait for
its hash verification and readiness marker:

```sh
systemctl start photos-models.service
```

The unit conflicts with both Immich units, so they cannot run while model directories are replaced. After successful
provisioning, start them again:

```sh
systemctl start immich-machine-learning.service immich-server.service
```

Do not run any smart-search or facial jobs merely because the same model revisions were downloaded again.

### Change a pinned model revision

A revision can change what a model computes even when its configured model name stays the same. Update the revision
and all affected file hashes together in `default.nix`; a new revision with old hashes must fail provisioning rather
than start with unverified files. Treat a revision change as a model change: existing embeddings and face results
were produced by the previous model files.

After the configuration carrying the new pins is active:

1. Take a successful backup before rebuilding search or facial data:

   ```sh
   systemctl start restic-backups-nightly.service
   ```

2. Provision the new models and restart Immich as in the refetch procedure. Do not start Immich if provisioning or
   hash verification fails.
3. If the smart-search model changed, open **Administration → Job Queues** and run **Smart Search → All**.
   **Missing** is insufficient because every existing embedding belongs to the previous model revision.
4. If either facial model changed, first let any required thumbnail generation finish. Run **Face Detection → All**
   and wait for it to finish, then run **Facial Recognition → All**. Facial recognition depends on face detection and
   thumbnails, so this order must not be reversed. Smart Search is independent of that chain.

Review named and merged people after the facial jobs complete, and restore the pre-upgrade backup if the rebuilt
results are unacceptable. Do not assume that manually curated facial results survive a model rebuild.
