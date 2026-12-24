# RustDesk server

This module runs the OSS RustDesk signal and relay daemons, `hbbs` and `hbbr`, as
`rustdesk-signal.service` and `rustdesk-relay.service`. Both use the same server key. Clients must present its
public half for registrations and relay connections; an unkeyed relay would accept every client.

The private key comes from the importing host's agenix secret, `remote-desktop-key.age`. The decrypted secret is
linked as `/var/lib/rustdesk/id_ed25519`; do not replace that link or edit its target directly. Both daemons refuse
to start without it rather than silently generating a different server identity.

## State and backup

The only persistent service data beyond the agenix-managed server key is `/var/lib/rustdesk/db_v2.sqlite3`. It
contains OSS peer-registration records. There are no server-side user accounts, address books or per-client server
keys, and the relay daemon keeps no database. Logs go to the journal.

The module registers all of `/var/lib/rustdesk` with the nightly backup, so the peer database is backed up. There is
no separate database dump. The authoritative copy of the private key is the encrypted secret in the fleet's
repository, not generated state in that directory; the general backup also preserves the machine identity needed to
decrypt it.

The public key is deterministically derived from the private key. The daemons do not recreate an
`id_ed25519.pub` file when they start from an existing private key, and this module does not require that file.
Keep the public-key text from key generation for client setup, or read it again from the daemon logs:

```sh
journalctl -u rustdesk-signal.service -u rustdesk-relay.service | grep 'Key:'
```

After a restart, use the newest startup entry from each unit and check that both show the same key.

## Create the server key

Generate the pair offline with the utility shipped in the same `rustdesk-server` package as the daemons:

```sh
rustdesk-utils genkeypair
```

It prints `Public Key:` and `Secret Key:` values, writes no files and starts no listener. An OpenSSH or PEM private
key is not compatible.

Put only the secret-key value into the host's `remote-desktop-key.age`, using the fleet's secrets list and `agenix
-e`. Its recipients are the importing host and the admins. The value must be one unwrapped line of standard base64
encoding the 64-byte libsodium signing key; one trailing newline is accepted. A malformed value makes the daemons
exit instead of creating a replacement key.

The public-key value is not secret. Retain it for the initial client configuration below, then deploy the
configuration and secret. Check both units and their logged keys before configuring clients.

## Configure each client once

On every controlling and controlled client, open **Settings → Network → ID/Relay Server** and enter:

| Field | Value |
|---|---|
| ID Server | The DNS name on which the fleet publishes this RustDesk server. With the default ports, no port suffix is needed; `:21116` is also accepted. |
| Relay Server | Leave blank. The signal server names the relay: the fleet's domain at port 21117, or what `signal.relayHosts` says. |
| API Server | Leave blank. Account login and the web console are Pro features, not part of this OSS service. |
| Key | The server's public key: the base64 value printed as `Public Key:`, without the label or surrounding whitespace. If an `id_ed25519.pub` file was saved separately, this is its trimmed contents. |

Set these values on both sides of a connection. Repeating this setup is necessary only when the server's DNS name
or key changes.

## Restore after server or state loss

First deploy the configuration and the same `remote-desktop-key.age`. On a replacement host, restore its machine
identity or re-encrypt the existing secret to the replacement identity using the fleet's secrets procedure. Never
let the daemons generate a new key when the intention is to preserve the existing server identity.

To restore the peer records as well:

1. Follow the [general backup restore procedure](../restic-backup/README.md), choosing a snapshot from before the
   loss. The service state path to restore is `/var/lib/rustdesk/db_v2.sqlite3`; there is no service database dump.
2. Stop both daemons:

   ```sh
   systemctl stop rustdesk-signal.service rustdesk-relay.service
   ```

3. Copy the staged database back to `/var/lib/rustdesk/db_v2.sqlite3`, preserving its metadata, and ensure it is
   writable by the service user:

   ```sh
   chown rustdesk:rustdesk /var/lib/rustdesk/db_v2.sqlite3
   ```

4. Leave the managed `id_ed25519` link in place, start both units and verify their logs:

   ```sh
   systemctl start rustdesk-signal.service rustdesk-relay.service
   journalctl -u rustdesk-signal.service -u rustdesk-relay.service | grep -E 'Private key comes|Key:'
   ```

   Both units must report the intended, identical public key.

If only the peer database was lost, restoring it is optional: the service can start with an empty database and
peers register again, but the previous registration records are gone.

When the DNS name and server key are unchanged, clients need no reconfiguration. Their RustDesk IDs belong to their
own client configurations and survive a server restore. If the replacement server uses a different DNS name, change
**ID Server** on every client as above.

If the private key itself is unrecoverable, the public key and peer database cannot reconstruct it. Perform the
rotation below and reconfigure every client.

## Rotate or revoke the server key

Rotation is also the revocation procedure when the private key may have been disclosed.

1. Generate a new pair with `rustdesk-utils genkeypair`.
2. Replace the contents of `remote-desktop-key.age` with the new secret-key line, preserving its recipients, and
   switch the host to install it.
3. Restart both daemons so that neither continues accepting the old key:

   ```sh
   systemctl restart rustdesk-signal.service rustdesk-relay.service
   ```

4. Inspect the newest startup log entry from each unit. Both must show the same new public key and neither may
   report a malformed private key. Only then is the rotation complete.
5. Replace **Key** on every controlling and controlled client with the new public key. Leave the peer database
   unchanged; it contains no server key or account state that needs updating.

After both daemons have restarted, subsequent registrations and relay requests using the old public key fail.
Clients retain their own RustDesk IDs, but every client must receive the new server key before it can use the
service again.

OSS has no per-client account or key revocation list: all authorised clients share the server public key. Removing
one client's access therefore requires a network restriction outside this module, or a server-key rotation with the
new key distributed only to the clients that remain authorised. A public key is not a secret and cannot be
meaningfully revoked on its own; rotate when the corresponding private key is compromised.
