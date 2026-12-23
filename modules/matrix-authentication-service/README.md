# Matrix authentication

The importing host runs Matrix Authentication Service (MAS) at `https://auth.` followed by `fleet.domain`. Synapse
delegates sign-in to it, and MAS delegates that sign-in to the fleet's Kanidm issuer. Element X uses native OIDC;
Element's web and desktop apps use MAS's Matrix compatibility endpoints.

There is no Matrix password, local sign-up, provider-selection page or MAS guest account. The first successful
Kanidm authorization creates the MAS account under the person's short Kanidm username. If that account already
exists and has no other identity linked for this provider, the first sign-in links it and keeps its data. MAS imports
the display name and email address without asking the person to choose replacements.

## Sign in

1. In Element X or Element's web or desktop app, select the fleet's Matrix homeserver and start signing in.
2. Continue in the browser to Kanidm. Use a passkey, or a password with its one-time code.
3. Return to the Matrix client. On a first sign-in, the account is created automatically; there is no separate
   Matrix registration step.

Only members of Kanidm's `matrix-authentication-service-users` group can complete authorization. An administrator
adds or removes people in that group in Kanidm. Removing membership stops new sign-ins, but does not end sessions
that MAS has already issued.

The account-management page is `https://auth.<fleet-domain>/account/`. A lost password or passkey is reset in
Kanidm, not in MAS. Each person must separately keep their Matrix encryption recovery key; neither MAS nor a
database restore can recover encrypted message history without it.

## State and backup

All MAS accounts, sessions and upstream-provider links live in its `matrix-authentication-service` PostgreSQL
database. The module registers that database for a dump immediately before every nightly backup, at
`/var/backup/postgresql/matrix-authentication-service.sql.gz`. MAS runs migrations automatically when it starts.
Its runtime and state directories contain no additional persistent data to back up.

The encryption secret and signing key are agenix files, not generated state. Restore them with the host's other
secrets before starting MAS. The repository and its clones carry their encrypted forms; the host identity needed to
decrypt them is covered by the host backup.

To restore MAS:

1. Follow the [backup restore procedure](../restic-backup/README.md), selecting a snapshot by a date before the
   loss rather than `latest`.
2. Stop `matrix-authentication-service.service` and Synapse so neither can write during the restore.
3. Restore the database dump and load it with the [database procedure](../postgresql/README.md). Restore the
   encryption secret, signing key and shared homeserver secret if they are not already deployed.
4. Confirm that the restored database is present and that the secret files decrypt to the values used by the old
   installation. Start MAS and then Synapse, and check an existing session and a fresh Kanidm sign-in.

Never replace the encryption secret during a restore. It encrypts database fields, and changing it loses the
encrypted information even when the database itself was restored successfully.

## Bring in accounts from a Synapse without MAS

MAS refuses a first sign-in whose name already belongs to an account it does not know, so an existing Synapse's
accounts are copied into it once. Stop Synapse and MAS, and make a readable copy of the old `homeserver.yaml` with its
database settings. Then, as the MAS user and with MAS's own configuration:

```sh
mas-cli --config <mas-config> syn2mas check --synapse-config <old-homeserver.yaml>
mas-cli --config <mas-config> syn2mas migrate --synapse-config <old-homeserver.yaml> --dry-run
mas-cli --config <mas-config> syn2mas migrate --synapse-config <old-homeserver.yaml>
```

MAS's database must hold no accounts yet. The accounts, their devices and their sessions carry over, and each person's
first Kanidm sign-in links to the account with their short name.

## Secrets

Generate each random value independently with `openssl rand -hex 32`. Generate the signing key with
`openssl genrsa 4096`. Put the values into the files through the fleet's agenix editing procedure; never put their
plaintext in Nix or commit an unencrypted copy.

| File below the fleet's secrets directory | Contents and recipients |
|---|---|
| `<host>/matrix-authentication-encryption.age` | Exactly 32 bytes encoded as 64 hexadecimal characters. Encrypt it to the MAS host and the admins. This value is permanent: MAS has no supported rotation for it. |
| `<host>/matrix-authentication-signing.age` | An RSA private key in PEM form. Encrypt it to the MAS host and the admins. MAS derives a stable key ID from the key. Keep the same key across restarts and restores; routine rotation is not supported by the packaged release's documentation. |
| `shared/kanidm-matrix-authentication-service.age` | The bare confidential-client secret, with no assignment or JSON. Encrypt it to the Kanidm host, the MAS host and the admins. Kanidm and MAS read the same value. |
| `shared/matrix-authentication-synapse.age` | A high-entropy shared secret, with no assignment or JSON. Encrypt it to every host running MAS or its Synapse, and to the admins. If both run on one host, list that host once. |

MAS receives all four files as systemd credentials. Their paths in the generated configuration resolve only while
the unit's credentials are available.

To rotate the Kanidm client secret, install the replacement on both receiving hosts, let Kanidm's provisioning apply
it, and restart MAS so it rereads the file. Existing Matrix sessions remain MAS sessions; only new upstream sign-ins
use the client secret.

To rotate the MAS–Synapse shared secret, install the same replacement for both services and restart both. Synapse
reads its copy at startup, and MAS also rereads its configuration only at startup. Coordinate the restart because
delegated authentication cannot authenticate requests while the two values differ.

### Synapse's matching configuration

Synapse must use `fleet.domain` as its `server_name` and enable its `matrix_authentication_service` section. Its
endpoint is `http://127.0.0.1:8083/`, which has MAS's discovery and OAuth resources mounted. Its `secret_path` must
be an agenix-deployed copy of `shared/matrix-authentication-synapse.age`, readable by the Synapse service user; do
not write the secret inline. MAS calls Synapse's administration API over `http://127.0.0.1:8008` to provision
users.

The same shared `.age` file can therefore have two agenix declarations with different local ownership: one consumed
as MAS's systemd credential and one consumed directly by Synapse. No MAS bootstrap or provisioning command is
needed before Synapse starts.

## Find, lock and remove access

Run MAS commands on its host while its service and PostgreSQL are running. The unit uses a dynamic user, so run the
CLI as that user: this preserves peer-authenticated database access and lets it read the unit's credentials. This
module installs `mas-cli` and uses no extra configuration files.

```sh
mas_admin=(
  sudo -u matrix-authentication-service
  mas-cli
  --config /run/matrix-authentication-service/config.yaml
  manage
)
```

The MAS username is the Kanidm short name. For a Matrix ID of the form `@<short-name>:<fleet-domain>`, use only
`<short-name>`:

```sh
username='<kanidm-short-name>'
```

The packaged CLI has no general user-search or user-show command. Verify an exact username and inspect the sessions
that would be affected with the non-mutating dry run:

```sh
"${mas_admin[@]}" kill-sessions "$username" --dry-run
```

Lock and later unlock the account with:

```sh
"${mas_admin[@]}" lock-user "$username"
"${mas_admin[@]}" unlock-user "$username"
```

A lock blocks account actions but deliberately preserves sessions and tokens; they work again after an unlock. To
revoke those sessions as well, run:

```sh
"${mas_admin[@]}" kill-sessions "$username"
```

Removing the person from `matrix-authentication-service-users` is sufficient when existing sessions may live out
their normal lifetime. Lock and kill sessions when access must stop immediately.

Deactivation is stronger than removal from the group or locking: it invalidates sessions and asks Synapse to make
the account leave its rooms. Use it only when that consequence is intended:

```sh
"${mas_admin[@]}" lock-user "$username" --deactivate
```

Reverse both effects with:

```sh
"${mas_admin[@]}" unlock-user "$username" --reactivate
```

MAS's administration API is not mounted on the public listener. These on-host commands are the account-administration
path; the public GraphQL resource serves the signed-in person's own account-management pages.
