# Sharing

MicroBin passes text and files between a person's devices or to friends. Pastes can be private, unlisted or
encrypted in the browser. Uploads are limited to 2 GB, or 256 MB when encrypted in the browser.

MicroBin's telemetry and update checking are disabled. It moves with the fleet's package set.

## MicroBin access and credentials

There are no per-person MicroBin accounts. Everyone allowed to upload uses the same shared uploader password, and
administrators use the shared admin login. Consequently, removing one person's access means changing the relevant
shared password and giving its replacement only to the people who should retain access.

The admin login form is `/auth_admin`, and the administration page is `/admin/`.

`secrets/<host>/share-auth.age`, where `<host>` is the host directory of the machine importing this module, is an
environment file containing exactly:

- `MICROBIN_ADMIN_USERNAME`
- `MICROBIN_ADMIN_PASSWORD`
- `MICROBIN_UPLOADER_PASSWORD`

Both passwords are independent random plaintext values, not hashes. The admin password must not be empty or the
published `m1cr0b1n` default, and the uploader password must not be empty or whitespace-only; the service refuses
to start otherwise. The [web README](../nginx-edge/README.md#microbin) gives the procedure for generating the complete
file without printing the passwords.

### Change or revoke a password

Edit the existing secret from the fleet repository root, changing only the intended assignments:

```sh
read -rp 'Host directory of the MicroBin machine: ' SHARE_HOST
(
  cd secrets
  agenix -e "${SHARE_HOST}/share-auth.age"
)
unset SHARE_HOST
```

Use independently generated values when replacing both passwords. Deploy the changed secret to the MicroBin
machine, then restart and check the service:

```sh
systemctl restart microbin.service
systemctl is-active microbin.service
journalctl -u microbin.service -n 50 --no-pager
```

Verify an admin login and a small upload after changing the respective credential. MicroBin reads the environment
file only when the process starts, so deploying without restarting leaves the old passwords in use.

The uploader password is submitted with each upload and checked against the currently running configuration. There
is no uploader session or authorization cookie. After a password change and restart, the old password simply fails
the next upload; there is no retained browser authorization to revoke separately.

The admin panel likewise has no login cookie, server-side session or logout operation. After a password change and
restart, a new admin login requires the new password, and reloading an old admin page returns to the login form. An
already rendered admin page is static HTML and may remain visible in that browser; rotating the password cannot
erase information already displayed there.

To withdraw a capability without stopping MicroBin, replace its password with a fresh random value and do not
disclose that value. Do not leave either password empty or restore the default admin password.

## MicroBin lifetime and deletion

The creator selects each paste's lifetime:

- from one minute to one week, with one day as the default; or
- deletion after the selected number of reads.

Age expiry and read-limit expiry automatically delete the stored content. A one-minute test paste is a convenient
way to check automatic deletion without leaving test content behind.

## State, backup and recovery

Until they expire or are deleted, MicroBin pastes and their uploaded files live only under `/var/lib/microbin`, in
its paste database and uploaded-file storage. This includes unexpired content; none of it is copied into the
nightly backup.

That exclusion is deliberate: pastes are transient and their creator's selected age or read limit is their retention
policy. `/var/lib/microbin` is not durable service state and must not be restored as though it were. A reinstall
also starts with empty paste storage rather than carrying an old database forward.

After a host or data loss, deploy the service and its encrypted `share-auth.age` credential file, rotating any
password whose confidentiality is in doubt. There is no paste backup from which to recover the old database, links,
remaining lifetimes or read counts. Content that is still needed must be uploaded again from an owner's retained
original, with a lifetime or read limit selected for the new paste. Recreating content this way does not revive or
extend the old paste's selected lifetime; expired, deleted or otherwise lost content for which nobody retained an
original is unrecoverable.
