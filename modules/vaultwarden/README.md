# Passwords

Vaultwarden serves the `vault` name below `fleet.domain` on the importing host. People keep private vaults and can
share common credentials through an organization. Open registration is disabled; accounts are created by invitation.

Use the Bitwarden browser extension, the web vault on that name, or the phone app from Bitwarden's F-Droid
repository. The web vault remains enabled.

**Nobody else knows a person's master password, and the server cannot recover it.** Losing it means losing the vault
unless the owner granted emergency access beforehand. Deleting and recreating the account only starts a new, empty
vault; it does not recover the old data.

Sends remain enabled for handing someone a password, note or SSH key through an expiring link. Each account may keep
1 GB of attachments and 1 GB of Sends, and each organization may keep 1 GB of attachments. These limits have one
server-wide value: raising an account's limit requires raising the same limit for every account.

nginx accepts Vaultwarden uploads up to 600 MB, covering the clients' 500 MB attachment limit, or 100 MB from a
phone, plus encryption and form overhead. Its access log omits query strings because they can contain credentials.

Website icons are fetched directly from each site by Vaultwarden and cached locally; no icon vendor is used. While
outside connectivity is unavailable, missing icons simply do not appear.

There is no push relay. Browser extensions and desktop applications synchronize live over the server's WebSocket.
The F-Droid phone app has no push synchronization and updates when opened or manually refreshed.

## Server administration

The importing host must set:

- `homelab.passwords.adminNetworks` to every trusted home-network CIDR and the VPN client range;
- `homelab.passwords.mailbox` to the full address of the vault's dedicated service mailbox;
- `homelab.backup.peer` as required by the [backup module](../restic-backup/README.md).

The admin page is `/admin` on the vault's public name. It answers only from `adminNetworks` and requires the admin
token as well.

Listeners, mail, registration, storage limits and feature switches are declared in Nix. Do not save instance settings
in the admin page: values saved there override the environment and take effect immediately. The service removes the
saved `config.json` before every start, so the next start returns to the declared configuration, but deletion at
start-up does not prevent a temporary admin-page change while the service is running. Use the admin page for account
management and diagnostics, not for changing the declared server configuration.

## Invitations and account removal

### Invite a person

1. Open the admin page from an allowed network and authenticate with the admin token.
2. In the Users overview, enter the person's email address in the invitation form and submit it.
3. The person follows the emailed link and finishes registration, choosing their own master password.

The emailed invitation token expires after five days. For someone who has not completed registration, use the user
row's **Resend invitation** action to issue another message. The admin page has no separate copy-invitation-link
action. If the message was lost, the invited address can also register through the web vault's sign-up page while its
server invitation remains valid; this does not enable registration for other addresses.

Explain the unrecoverable-master-password warning to every new user and recommend setting up emergency access before
storing anything important.

### Deauthorize or disable an account

The user row's **Deauthorize sessions** action ends its existing sessions without deleting vault data. **Disable** is
stronger: it prevents the account from being used and also deauthorizes its sessions. Use these separately from
account deletion.

### Delete an account

Account deletion is permanent. Before deleting it, export anything the owner needs and ensure the person is not the
last confirmed Owner of an organization. The server refuses to delete such a user.

In the Users overview, choose the user's delete action and confirm by typing the full email address. Deletion
removes:

- the personal vault's items and their attachment files;
- the user's Sends and their files;
- folders, favorites, devices, sessions and login requests;
- organization membership records, while organization-owned items remain with the organization;
- emergency-access grants involving the user;
- all two-factor methods and the two-factor recovery secret;
- any pending registration invitation and the user record itself.

To remove someone only from the shared organization, remove their organization membership instead; do not delete
their personal account.

## The shared organization

Organization onboarding has three stages: invitation, acceptance and confirmation.

1. An Admin or Owner opens the web vault, uses the product switcher to enter the **Admin Console**, and opens
   **Members**.
2. Choose **By email**, enter the address, select the member's role and send the invitation.
3. The invited person fully logs into the web vault and accepts the invitation. The emailed invitation is valid for
   five days.
4. An Admin or Owner returns to **Members**. Compare the displayed fingerprint phrase with the phrase in the new
   member's **Settings › My account**, then select the accepted member and confirm them.

Member management requires an Admin or Owner; a Manager cannot invite or revoke members on this server. Confirming a
member whose role is Manager, Admin or Owner additionally requires an Owner.

Temporarily revoking access preserves the membership. Permanently removing a member deletes only that membership:
the person's account and private vault remain usable, and organization-owned items stay in the organization.

Before removing, demoting or deleting the last confirmed Owner, first make another confirmed member an Owner and
verify that change. The server otherwise refuses the operation to prevent an ownerless organization.

## Two-factor login and passkeys

### Authenticator application

In the web vault, open **Settings › Security › Two-step login** and choose **Authenticator app**:

1. Confirm the master password or the requested one-time code.
2. Scan the displayed QR code with the authenticator application.
3. Enter the rotating six-digit code to confirm setup.
4. Save the displayed two-factor recovery code somewhere available during a lockout.

Losing every second factor and the recovery code can permanently lock the account even when the master password is
still known.

After verifying the person's identity independently, a server administrator can use that user's **Remove 2FA** action
in the admin Users overview. This removes every two-factor provider, clears remembered two-factor devices and deletes
the recovery secret. It is a recovery operation, not a substitute for verifying who is asking.

### Passkeys

The server and clients support three distinct cases:

- **Passkeys for other websites:** a current Bitwarden browser extension can store and use them as ordinary vault
  items. Unlocking the vault still requires the master password. Losing such a passkey requires re-registering with
  the other website; it does not damage the vault.
- **A passkey or FIDO2/WebAuthn credential as a second factor:** add it from **Settings › Security › Two-step
  login**. HTTPS and the configured vault origin are already supplied by the server. The master password is still
  required to obtain and decrypt the vault. Keep the recovery code, and use verified admin-side two-factor removal if
  every credential is lost.
- **Passwordless vault login with passkey-based vault decryption:** Vaultwarden does not support this, and its web
  vault hides that setting. A master password is always required.

## Emergency access

Grant emergency access before it is needed. The granting person chooses the trusted contact and the waiting period in
their own client.

1. In the web vault's emergency-access settings, invite the trusted contact by email. Select **Takeover** and a wait
   of **three days**.
2. The contact accepts the emailed invitation within five days.
3. After notification of acceptance, the granting person confirms the contact. Only then is the encrypted vault key
   made available for a future approved recovery.
4. During an emergency, the contact requests access. The granting person can approve or reject the request. Without a
   decision, the request becomes eligible after the three-day wait; Vaultwarden's timeout job checks these requests
   hourly.
5. For Takeover, the contact creates a new master password and then has permanent read/write access to the former
   personal vault.

Takeover deliberately has severe effects: it replaces the old master password, deletes the grantor's two-factor
methods, invalidates existing sessions by resetting their security stamp, and removes the grantor from organizations
except those where they are an Owner. Organization ownership itself is not taken over by this operation.

Invitations, acceptance notices, access requests and approvals use the vault's configured mail account.

## Rotate the admin token or mail password

The importing host's `vault-admin.age` contains exactly two systemd environment assignments: `ADMIN_TOKEN` and
`SMTP_PASSWORD`. Keep both when editing either one. Follow the fleet's secret list and normal secret-editing
procedure so the file retains its intended recipients.

### Admin token

Prefer an Argon2id PHC string over a plain-text token. Generate it from a fresh, long random token using the binary
already deployed on the password host:

```sh
vaultwarden_bin=$(
  systemctl cat vaultwarden.service |
    grep -m1 -o '/nix/store/[^ ]*/bin/vaultwarden'
)
"$vaultwarden_bin" hash --preset bitwarden
```

From the fleet repository root, select the host and edit the secret:

```sh
read -rp 'Password host directory under secrets/: ' PASSWORD_HOST
(
  cd secrets
  agenix -e "${PASSWORD_HOST}/vault-admin.age"
)
```

Replace only the `ADMIN_TOKEN` value and preserve `SMTP_PASSWORD`. Enclose the PHC string in single quotes. systemd
keeps its contents verbatim and performs no `$` interpolation inside those quotes, so do not double the dollar signs
as container-oriented examples sometimes require.

Deploy the secret, then load it on the password host:

```sh
sudo systemctl restart vaultwarden.service
```

The restart rereads the environment and removes any saved `config.json`. Verify a fresh admin-page login.

Changing the token does **not** revoke admin sessions that are already authenticated. They remain valid until logout
or the normal 20-minute admin-session expiry. Consequently, token rotation alone is not immediate revocation after a
suspected admin-session compromise.

### Mail password

Manage Vaultwarden's dedicated service account as described in the [mail README](../stalwart-mail/README.md). Its full
address, supplied as `homelab.passwords.mailbox`, is both its SMTP login and sender address.

After generating a new random password and changing that account's password in the mail server:

1. From the fleet repository root, edit the same secret:

   ```sh
   read -rp 'Password host directory under secrets/: ' PASSWORD_HOST
   (
     cd secrets
     agenix -e "${PASSWORD_HOST}/vault-admin.age"
   )
   unset PASSWORD_HOST
   ```

2. Replace only the `SMTP_PASSWORD` assignment, preserving `ADMIN_TOKEN`.
3. Deploy the secret and restart Vaultwarden on its host:

   ```sh
   sudo systemctl restart vaultwarden.service
   ```

   A deployed secret alone does not change the running process's environment.
4. Open the admin page's **Settings** section and use **Test SMTP** in the SMTP group. The only required input is one
   recipient email address. The test uses the running server's complete SMTP configuration, so it checks
   authentication and delivery as well as connectivity. If the page reports unsaved configuration changes, reload it
   rather than saving those changes into `config.json`.
5. Confirm that the test message arrives. Invitations and emergency-access notices use the same mail settings.

## State and nightly backup

| State | Location | Treatment |
|---|---|---|
| File-Send contents | `/var/lib/vaultwarden/sends` | Backed up so existing file Sends survive a restore; text Sends live in the database |
| Icon cache and temporary uploads | `/var/lib/vaultwarden/icon_cache` and `/var/lib/vaultwarden/tmp` | Regenerable and not backed up |
| Saved admin-page settings | `/var/lib/vaultwarden/config.json` | Not backed up and removed before each service start |
| Service database | PostgreSQL database `vaultwarden` | Dumped immediately before the nightly backup |
| Token-signing key | `/var/lib/vaultwarden/rsa_key.pem` | Not backed up; the private key is regenerated if absent and the public half is derived in memory |
| Vault attachment files | `/var/lib/vaultwarden/attachments` | Backed up; required for the corresponding vault items |

The database contains accounts, encrypted vault items, organization memberships, two-factor configuration,
emergency-access records and Send metadata. A database dump without the attachment directory is not a complete vault
restore.

Losing the RSA signing key does not lose vault data, but it logs out every existing session and invalidates emailed
invitation tokens already issued. Resend affected invitations after the service starts with a replacement key.

The common [backup README](../restic-backup/README.md) covers repository access, snapshots and credential recovery. The
[database README](../postgresql/README.md) describes the dump format and PostgreSQL lifecycle.

## Restore Vaultwarden

Perform this on the password host as root. First follow the common backup procedure for repository access, including
its temporary address mapping if DNS is unavailable. Use one root shell:

```sh
set -euo pipefail
```

1. **Choose a snapshot from before the loss.** Never substitute `latest`, which may already contain the damage.

   ```sh
   restic-nightly snapshots
   read -r -p 'Vaultwarden snapshot ID from before the loss: ' snapshot
   ```

2. **Restore the two file folders and the registered database dump into staging.** Inspect the snapshot if its paths
   need confirmation.

   ```sh
   staging=$(mktemp -d)
   restic-nightly ls "$snapshot"
   restic-nightly restore "$snapshot" \
     --target "$staging" \
     --include /var/lib/vaultwarden/attachments \
     --include /var/lib/vaultwarden/sends \
     --include /var/backup/postgresql/vaultwarden.sql.gz

   test -d "$staging/var/lib/vaultwarden/attachments"
   test -d "$staging/var/lib/vaultwarden/sends"
   test -f "$staging/var/backup/postgresql/vaultwarden.sql.gz"
   ```

3. **Stop Vaultwarden, put back the dump and replace both file folders.** Keep the replaced folders aside until all
   checks pass.

   ```sh
   systemctl stop vaultwarden.service

   install -o postgres -g postgres -m 0600 \
     "$staging/var/backup/postgresql/vaultwarden.sql.gz" \
     /var/backup/postgresql/vaultwarden.sql.gz

   data_dir=/var/lib/vaultwarden
   previous=$(mktemp -d /var/lib/vaultwarden.before-restore.XXXXXX)

   for folder in attachments sends; do
     if [ -e "$data_dir/$folder" ]; then
       mv "$data_dir/$folder" "$previous/$folder"
     fi
     cp -a "$staging$data_dir/$folder" "$data_dir/$folder"
   done

   chown -R vaultwarden:vaultwarden \
     "$data_dir/attachments" \
     "$data_dir/sends"
   ```

   Do not merge the staged folders into the live ones: replacement prevents files created after the selected snapshot
   from surviving as orphans. An existing RSA key outside those folders is left alone. On a full loss where it is
   absent, Vaultwarden creates a new one at startup and everyone must log in again.

4. **Replace the database while PostgreSQL remains running.**

   ```sh
   database=vaultwarden
   dump=/var/backup/postgresql/vaultwarden.sql.gz

   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres --set=database="$database" \
     <<<'DROP DATABASE :"database" WITH (FORCE);'

   sudo -u postgres sh -c \
     'set -o pipefail; gunzip -c "$1" | psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres' \
     sh "$dump"

   systemctl restart postgresql-setup.service
   ```

   The dump is a plain SQL script containing database creation and ownership statements; do not use `pg_restore`.
   Re-running `postgresql-setup` reapplies the declared ownership and connection restrictions.

5. **Verify database rows before starting Vaultwarden.** These are read-only checks:

   ```sh
   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname vaultwarden <<'SQL'
   SELECT count(*) AS users FROM users;
   SELECT count(*) FILTER (WHERE enabled) AS enabled_users,
          count(*) FILTER (WHERE NOT enabled) AS disabled_users
   FROM users;
   SELECT count(*) AS ciphers FROM ciphers;
   SELECT count(*) AS trashed_ciphers FROM ciphers WHERE deleted_at IS NOT NULL;
   SELECT count(*) AS attachments FROM attachments;
   SELECT count(*) AS sends FROM sends;
   SELECT count(*) AS organizations FROM organizations;
   SELECT count(*) AS organization_memberships FROM users_organizations;
   SELECT count(*) AS emergency_access_grants FROM emergency_access;
   SELECT count(*) AS pending_invitations FROM invitations;
   SQL
   ```

   Check that the counts are consistent with the selected snapshot and the expected accounts. Accounts, memberships,
   credentials and vault changes made after that snapshot are naturally absent.

6. **Match attachment rows to files.** Enumerate both sides:

   ```sh
   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname vaultwarden \
     --command='SELECT cipher_uuid, id, file_size, file_name FROM attachments ORDER BY cipher_uuid, id;'

   (
     cd "$data_dir/attachments"
     find . -type f -printf '%P %s\n' | sort
   )
   ```

   An attachment row requires this file, with the same size:

   ```text
   /var/lib/vaultwarden/attachments/<cipher_uuid>/<attachment id>
   ```

   Every file beneath `attachments/` must correspond to a row's `<cipher_uuid>/<id>` pair. Investigate every missing
   file, size mismatch or orphan before starting the service.

   For Sends, compare:

   ```sh
   sudo -u postgres psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname vaultwarden \
     --command='SELECT uuid, atype FROM sends ORDER BY uuid;'

   find "$data_dir/sends" -mindepth 1 -printf '%P\n' | sort
   ```

   A file Send stores its file beneath `sends/<send uuid>/<file id>`. The file ID and original name are inside the
   Send's database data, so SQL can verify the Send UUIDs but this check does not enumerate the expected file IDs.
   Every file-Send directory must contain its file, and every directory beneath `sends/` must belong to a
   `sends.uuid` row. Text Sends need no file. A missing Send file degrades that Send; it does not indicate that other
   vault items are missing.

7. **Start and verify the service only after those checks pass.**

   ```sh
   systemctl start vaultwarden.service
   systemctl --no-pager --full status vaultwarden.service
   ```

   Log in as an account present in the selected snapshot, open personal and organization items, download a restored
   attachment and check a restored file Send. Verify that new invitations and emergency-access mail still work. If
   the signing key was regenerated, old emailed invitation links are invalid; resend invitations that are still
   needed.

8. **Clean up only after end-to-end verification.**

   ```sh
   rm -rf -- "$previous" "$staging"
   ```

   Remove any temporary `/etc/hosts` entry added for repository access.
