# Office

OnlyOffice Document Server serves the `office` name below `fleet.domain` and is used through Nextcloud at the `cloud`
name below the same domain. It has no standalone user accounts or document library. It fetches documents only from
Nextcloud, and requests between the two services are signed with one shared key.

Edits are saved back into Nextcloud while people work. Nextcloud's copy is authoritative.

## Signing key and revocation

### The shared Nextcloud signing key

Nextcloud's connector and the Document Server read the same secret. When the two roles run on different hosts, each
role host's `office-jwt.age` contains the identical value. Use the
[OnlyOffice signing-credential procedure](../nextcloud/README.md#onlyoffice-signing-credential) to create, install or
rotate it. That procedure updates both sides and restarts the required services; there is no separate Document Server
password to issue.

The signed tokens are stateless. The Document Server keeps no issued-token list and offers no per-token revocation.
It reads the shared key when `onlyoffice-docservice.service` starts, so editing the secret alone does not change the
running process or disconnect established co-editing sessions. After the rotation procedure restarts that service,
tokens signed with the old key fail when they are next verified.

Restarting the Document Server drops every editing connection. Changes already saved into Nextcloud survive, but
changes held only in its in-memory editing state do not. Before rotation, have everyone close their documents and let
saving finish. Afterwards, reopen a document through Nextcloud and run the checks below.

To remove one person's access, change that person's Nextcloud account, shares or client credentials through the
[Nextcloud procedures](../nextcloud/README.md); there is no separate OnlyOffice access list to edit.

### The cache-link signing nonce

nginx and the Document Server share a second, disposable credential for signed cache-file URLs. It is independent of
the Nextcloud signing key. Rotating it makes previously issued cache links fail once the Document Server has been
restarted and nginx has reloaded its configuration.

`office-secrets.service` creates the nonce only when its file is missing or empty, so restarting that unit alone does
not rotate it. The Document Server reads the nonce during its start-up configuration rendering, while nginx reads it
when loading its configuration. A complete rotation therefore requires all of the following steps. Have everyone
close documents and let saving finish, then run these commands back to back:

```sh
sudo rm -f /run/onlyoffice-nginx/security-nonce.conf
sudo systemctl restart office-secrets.service
sudo systemctl restart onlyoffice-docservice.service
sudo systemctl reload nginx.service
```

The order keeps nginx from reloading while its included nonce file is absent and prevents the two sides from signing
and verifying with different values. The standalone converter issues none of these links and needs no restart for
this rotation. Reopening a document through Nextcloud issues fresh links. Finish with the checks below.

The nonce is under `/run`, so a boot also replaces it; cache links from before the boot do not survive.

## State and recovery

OnlyOffice has no authoritative service data to back up or restore. Documents, their saved versions and people's
accounts belong to Nextcloud. The office module accordingly registers no OnlyOffice files or database with the
nightly backup.

In this packaged build, the Document Server's database, queue, pub/sub and editing state use in-process memory
implementations. There is no persistent Document Server database or broker state to restore. Rendered configuration
and the cache-link nonce are generated again. `/var/lib/onlyoffice` holds generated files and the disposable document
cache, including working copies and “forgotten” files left when a finished document could not be delivered back to
Nextcloud.

A forgotten file can contain changes that never reached Nextcloud. After a failed save-back, inspect that diagnostic
residue before discarding it if those changes matter. It is not a backup and is not routinely restored.

After a machine recovery, deploy the configuration and restore access to the encrypted shared key through the normal
machine-secrets recovery. Do not restore an OnlyOffice cache or look for an OnlyOffice database dump. Run the checks
below.

A Nextcloud restore has no OnlyOffice data-restore step and no routine service-wide cache, database or queue purge.
Follow the [Nextcloud restore procedure](../nextcloud/README.md#restore-nextcloud), including closing editing sessions,
and then verify document editing and saving as below. Changes made after the selected Nextcloud snapshot are absent
from Nextcloud and cannot be recovered from OnlyOffice.

## Checks after an upgrade or recovery

1. Check the Document Server through its public HTTPS name:

   ```sh
   read -rp 'Document Server HTTPS origin: ' OFFICE_ORIGIN
   test "$(curl --fail --silent --show-error "${OFFICE_ORIGIN%/}/healthcheck")" = true
   unset OFFICE_ORIGIN
   ```

   Success is HTTP 200 with the exact body `true`. An unhealthy result is also HTTP 200, with body `false`, so
   checking the status alone is insufficient. The endpoint requires no JWT. Its database, queue and pub/sub checks
   exercise the in-process memory implementations. Its storage probe logs failures rather than changing the response
   to `false`, and it exercises neither the converter nor the Nextcloud integration.

2. Through Nextcloud, open a test office document with OnlyOffice, make a visible edit and wait for saving to finish.
   Close the editor and reopen the document from Nextcloud. Confirm that the edit is present and that another edit
   can be saved. This end-to-end check is required because the health endpoint does not prove that documents are
   fetched from or saved back to Nextcloud.

3. When an update also changes the Nextcloud connector, run the
   [connector update check](../nextcloud/README.md#connector-update-check) as well.
