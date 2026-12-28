# Kanidm

Kanidm is the fleet's only sign-in for the services listed below. People and their group memberships are managed by
hand; the module declares the OAuth2 clients and groups. There is no self-service sign-up.

All `kanidm` commands in this README run on the sign-in host. The NixOS client configuration points at its local
server, and the CLI is installed system-wide. Start with an administrative shell and log in; the command prompts for
the password without exposing it in the command line or environment:

```sh
sudo -i
kanidm login --name idm_admin
```

## Make a person

Use the short name that their existing service accounts already use where those accounts are to be adopted. A service
creates the account at the person's first sign-in; an existing account with the same short name, or the same mail
address for a service that matches by mail, becomes theirs together with its data.

```sh
read -r -p 'Short name: ' person
read -r -p 'Display name: ' display_name
kanidm person create "$person" "$display_name" --name idm_admin
kanidm person get "$person" --name idm_admin
```

Set the primary mail address when a service needs it. Further `--mail` arguments add aliases; the first address is the
primary one.

```sh
read -r -p 'Primary mail address: ' mail
kanidm person update "$person" --mail "$mail" --name idm_admin
```

Short names, display names and mail addresses are mutable. An integration that needs a stable external identifier must
use the person's Kanidm `uuid`, not one of those values.

### Put them in a service's groups

Every declared client has a `<client>-users` group and a `<client>-admins` group. Membership is managed by hand:
provisioning appends declared members but does not overwrite these groups, so a later switch neither removes a person
nor restores a membership an administrator removed.

| Service | Client |
|---|---|
| Agents' sites | `devbox-sites-login` |
| Forgejo | `forgejo` |
| Home Assistant, one client per host | `home-assistant-<host>` |
| Immich | `immich` |
| Jellyfin | `jellyfin` |
| Matrix | `matrix-authentication-service` |
| Nextcloud | `nextcloud` |
| Open WebUI | `open-webui` |
| Paperless | `paperless` |
| Trilium, one client per person | `trilium-<person>` |
| Vikunja | `vikunja` |

Set `client` to the appropriate value and add the person to its users group:

```sh
client=nextcloud
kanidm group add-members "${client}-users" "$person" --name idm_admin
kanidm group list-members "${client}-users" --name idm_admin
```

A service administrator belongs to **both** groups. The users group grants access and releases the client's scopes;
the admins group identifies their administrative role to the service.

Every admins group is in `two-factor-required`, so an administrator needs two factors. Kanidm checks that when a
credential is enrolled, not at each sign-in: someone who already has only a password keeps signing in with it. Before
adding such a person to an admins group, look at what they have, and let them enrol a passkey or one-time codes first:

```sh
kanidm person credential status "$person" --name idm_admin
```

Then add them:

```sh
kanidm group add-members "${client}-admins" "$person" --name idm_admin
kanidm group list-members "${client}-admins" --name idm_admin
```

## Enrol a passkey or a password

A person may enrol:

- a passkey, which is the preferred credential;
- a password and a TOTP authenticator. At sign-in Kanidm asks for the current one-time code before the password; or
- a password alone, unless they administer a service: the policy on `two-factor-required` refuses it.

Create a one-time credential-reset link for both initial enrolment and later credential recovery:

```sh
kanidm person credential create-reset-token "$person" --name idm_admin
```

The command prints a QR code, a reset URL and the equivalent `use-reset-token` command. On this host the QR code and the
URL name the local server: replace `https://localhost:8443` in the URL with Kanidm's public origin, and don't pass on
the QR code. Send the URL to the person over a private channel whose recipient has been verified; do not post it in a
shared room or copy it into logs. The person opens it in a browser and follows the enrolment flow.

The token works once and is invalidated when the reset is committed. It is valid for one hour by default. An
administrator can request a different lifetime with `--ttl <seconds>`, up to the upstream maximum of twenty-four
hours. If it expires or is lost before use, create a new one.

### A lost passkey

Verify the person's identity independently, then create a reset link as above and let them enrol a replacement
credential. Do not delete and recreate the person: that changes their stable identity and discards their memberships.

Treat the link as a way to enrol a new credential, not as fleet-wide session revocation. In particular, sessions
already opened by a relying service continue under that service's own rules. If the lost passkey or its device may be
under someone else's control, also remove the person's sessions and credentials in every service they could use, as
described below.

## Suspend or remove someone

To revoke only one service, remove the person from that client's groups and then end their existing sessions in the
service itself:

```sh
kanidm group remove-members "${client}-users" "$person" --name idm_admin
kanidm group remove-members "${client}-admins" "$person" --name idm_admin
```

For a reversible suspension of the whole person, expire their account. Clearing the expiry lifts the suspension:

```sh
kanidm person validity expire-at "$person" now --name idm_admin
kanidm person validity expire-at "$person" clear --name idm_admin
```

For permanent removal:

```sh
kanidm person delete "$person" --name idm_admin
```

Deletion stops new Kanidm sign-ins and removes the account from its groups. The deleted entry remains in Kanidm's
recycle bin for up to one week before final removal.

Suspension and deletion do not log the person out of relying services. Remove their account, active sessions, app
passwords and other retained credentials in each service they used: the agents' sites, Forgejo, every Home Assistant
instance, Immich, Jellyfin, Matrix, Nextcloud, Open WebUI, Paperless, their Trilium instance and Vikunja. Follow each
service's own README so that its data is retained or deleted deliberately. For the agents' sites, also see
[the sites-login runbook](../devbox-sites-login/README.md); an already issued oauth2-proxy browser cookie is not
revoked by deleting the Kanidm person.

## Add a service's client

Declare a new client in the module's `clients` set rather than creating it only by hand, so that a fresh installation
receives the same integration.

1. Choose the client name and use that exact name as the OAuth2 client ID. Add its `displayName`, `originLanding` and
   complete `redirectUrls` to `clients` in `default.nix`. Redirect URLs must match the relying service exactly,
   including its path and any trailing slash.
2. Leave the client confidential unless it is genuinely a public client that cannot hold a secret. A public client
   sets `public = true`; all others receive a `basicSecretFile` from the shared agenix secret described below.
3. Keep PKCE and ES256-signed tokens. The module automatically creates `<client>-users` and `<client>-admins`, maps
   `openid`, `profile`, `email` and `groups` for the users group, and prefers the person's short username.
4. For a confidential client, add `secrets/shared/kanidm-<client>.age` through the fleet's secrets runbook. Encrypt it
   to the sign-in host, the host running the relying service and every admin, as required by
   [ADR-0021](../../docs/decisions/ADR-0021-agenix.md). The service host must declare its own agenix reader for the
   same shared file.
5. Apply the configuration and restart `kanidm.service` if the switch did not restart it. Provisioning is an
   `ExecStartPost` step of that unit, so every start waits for the server and then applies the declared clients,
   groups and secrets.
6. Configure the relying service with one of these URLs, where `<origin>` is Kanidm's configured public origin,
   including its scheme and without a trailing slash:

   ```text
   Discovery: <origin>/oauth2/openid/<client>/.well-known/openid-configuration
   Issuer:    <origin>/oauth2/openid/<client>
   ```

   Use the issuer when the service appends the discovery path itself.
7. Request all four scopes. With this module's settings, `preferred_username` carries the short username, `email`
   carries the primary mail address, and `groups` carries each group's UUID and SPN. The claims are released only
   when the client requests their scopes and the person belongs to the mapped users group.
8. Add a test person to the users group and test both sign-in and denial for a person outside it. Then grant the
   admins group only to the people who administer the service.

Vikunja is the sole PKCE exception: it does not support PKCE and upstream does not intend to add it. Its declaration
therefore sets `disablePkce = true`, while its confidential-client secret remains mandatory. Do not copy this exception
to another client.

## Client secrets

For a confidential client, Kanidm and the relying service read the same value from the shared agenix file. On the
sign-in host its decrypted path is:

```text
/run/agenix/kanidm-<client>
```

The break-glass administrative passwords similarly appear as `/run/agenix/login-admin` and
`/run/agenix/login-idm-admin`. They are owned by the Kanidm runtime user and are not world-readable. Normal CLI use
should prompt for the password rather than print these files.

Generate each new client secret as a fresh random value. Never put it in a Nix expression, the Nix store, command
output, a ticket or a log. The fleet's secrets runbook supplies the commands for editing and re-encrypting agenix
files.

If inspection is unavoidable, an administrative shell can display the value Kanidm currently holds:

```sh
kanidm system oauth2 show-basic-secret "$client" --name idm_admin
```

Protect the resulting terminal output. Do **not** use `kanidm system oauth2 reset-basic-secret` here: that makes
Kanidm generate a value which the shared agenix file and relying service do not possess.

To rotate a secret:

1. Replace the contents of the one shared age file with a fresh random value, retaining exactly the recipients that
   consume or administer it.
2. Deploy the change to both the sign-in host and the relying service's host. Quiesce the relying service first if a
   short sign-in failure during rotation is unacceptable.
3. Restart `kanidm.service`; its provisioning step asserts the new file contents on the existing client.
4. Reload or restart the relying service so that it rereads the same decrypted value, then test a fresh sign-in.
5. If the old secret was exposed, also revoke appropriate active sessions at the relying service. Rotating a client
   secret authenticates future OAuth2 exchanges; it does not log out users who already have service sessions.

Provisioning reapplies the file's value whenever it changes, so later switches do not generate a different secret.

## Restore the database

Kanidm writes gzip-compressed JSON online backups into `/var/lib/kanidm/backups`, named
`backup-<RFC3339-UTC-timestamp>.json.gz`. That directory, rather than the live SQLite file, is registered with the
nightly backup. Restore a snapshot from **before** the loss; never substitute `latest`, which may already contain the
damage.

Use [the backup runbook](../restic-backup/README.md#restore-a-service) and restore only Kanidm's directory into
staging:

```sh
restic-nightly snapshots
read -r -p 'Snapshot ID from before the loss: ' snapshot
staging=$(mktemp -d)
restic-nightly restore "$snapshot" \
  --target "$staging" \
  --include /var/lib/kanidm/backups
find "$staging/var/lib/kanidm/backups" \
  -maxdepth 1 -type f -name 'backup-*.json.gz' -print
read -r -p 'Full path of the chosen online backup: ' backup_file
```

Restore only with the same Kanidm version that produced the backup, and never edit the JSON. Then stop both units
that can write to the database or provision it:

```sh
systemctl stop kanidm-access-setup.service kanidm.service
install -o kanidm -g kanidm -m 0600 \
  "$backup_file" /var/lib/kanidm/backups/restore.json.gz
sudo -u kanidm kanidmd database restore \
  -c /etc/kanidm/server.toml \
  /var/lib/kanidm/backups/restore.json.gz
```

The import replaces the configured database's contents, so moving the live SQLite file away is not necessary.
Continue only if the restore command succeeds. Starting Kanidm reruns its provisioning step; the separate access-setup
unit must then be rerun explicitly:

```sh
systemctl start kanidm.service
systemctl restart kanidm-access-setup.service
systemctl is-active kanidm.service kanidm-access-setup.service
journalctl -u kanidm.service -u kanidm-access-setup.service
rm -f /var/lib/kanidm/backups/restore.json.gz
rm -rf "$staging"
```

Check the restored people, groups and clients and perform a real service sign-in before returning the service to use.
Changes made after the selected snapshot, including hand-managed memberships, must be reviewed and reapplied where
still appropriate.

## When Kanidm is unavailable

There is no fallback login. While Kanidm is down, nobody establishes a new sign-in at a relying service, and an
administrator must not create a parallel service password to work around the outage.

Sessions and application credentials already issued by a service continue for as long as that service's own settings
allow; they do not require Kanidm to be consulted again. Repair or restore Kanidm to restore new sign-ins. Machine
administration over SSH is independent of Kanidm and remains available to the admins.
