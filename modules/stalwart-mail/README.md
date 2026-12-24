# Mail

An importing host runs Stalwart 1.x for `fleet.domain`. Its public mail name is `mail` followed by that domain; the
administration interface is at `/admin` on that name, and the Account Manager is at `/account`. Client discovery and
the MTA-STS policy use the `autoconfig`, `autodiscover` and `mta-sts` names under the same domain.

Settings, listeners, DKIM objects, report handling and generated DNS records are provisioned from Nix. Do not change
those in the web admin: a later provisioning run restores the declared values. Accounts, aliases, passwords and other
credentials are administered here.

The importing host must set:

- `homelab.mail.dnsServers` to a non-empty list of resolvers that remain reachable without international
  connectivity. Each entry contains `address` and `protocol` (`udp`, `tcp` or `tls`); `port` defaults to 53. Stalwart
  uses these servers for all of its DNS lookups rather than the host resolver.
- `services.stalwart.stateVersion` to the release that created the store. An existing installation keeps its recorded
  value; a fresh installation uses the current release. This records storage and identity naming and is not an
  upgrade setting.

Set `homelab.backup.peer` as required by the [backup module](../restic-backup/README.md).

On an empty store the certificate is registered only after the server's first start, and until the next one its own ports
show a self-signed one. So after an installation run `systemctl restart stalwart.service` once.

## Sign in as administrator

Sign in with username `admin` and the current underlying administrator password. This is the recovery administrator,
not an entry under Management › Directory › Accounts. It works in normal and recovery modes, has every permission and
can impersonate an account as `<account>%admin`. Keep its password out of mail clients and service configuration.

The mail host's `mail-admin.age` secret contains exactly that password, without a trailing newline: provisioning signs in
with it, so a hash of it would not do. To replace it, from the fleet repository root:

```sh
read -rp 'Mail host directory under secrets/: ' MAIL_HOST
(
  cd secrets
  agenix -e "${MAIL_HOST}/mail-admin.age"
)
```

Deploy the secret, then load it on the mail host:

```sh
sudo systemctl restart stalwart.service
```

Deploying alone does not restart Stalwart. Until the restart, the previous password remains valid. The same restart
also loads the DKIM credentials and reruns provisioning.

## Accounts and aliases

### Create a mailbox

In the web admin, open **Management › Directory › Accounts** and create a **User** account.

- **Name** is the address's local part, without the domain.
- Select the domain served by this host. The resulting full address is both the primary address and the normal
  IMAP/SMTP login.
- **Description** is the display name.
- Add a **Password** credential. A clear-text password is hashed by the server before storage; a supported password
  hash is stored as supplied.
- Set a finite `maxDiskQuota`, in bytes, appropriate to the account.

To attach an alias, edit its owner's account and add an alias with the required local part and the same domain.
Preserve a fleet's existing primary mailbox names when adding its extra public addresses as aliases.

An address or alias belongs to exactly one account. An enabled alias receives mail and may be used as the
authenticated envelope sender. The default user role also permits signing in with an alias, although the primary full
address remains the preferred client login.

### Service mailboxes

An SMTP-only service uses the same **User** account type as a person. Its mailbox can remain unused; give it a finite
`maxDiskQuota` and an independent random password. Choose its local part when creating it and use the resulting full
address as the consumer's SMTP username.

Create separate accounts for each sending service, including certificate notices, file-service notices and password
vault invitations. Put each password only in the credential file named by that consumer's own module and the fleet's
`secrets/secrets.nix`; do not share a service password with another consumer or with the recovery administrator.
Certificate notices go to `fleet.certificateContact`, while the certificate sender uses its own service mailbox.

### Reset or recover a password

An administrator can open the account under **Management › Directory › Accounts** and replace the `secret` in its
**Password** credential. Use a fresh password; the server hashes a clear-text value before storing it.

A password change signs out every OAuth application belonging to the account and removes their connected applications.
It does **not** remove app passwords or API keys. Delete those secondary credentials separately from the account's
credentials when they are no longer trusted.

For a suspected compromise, first suspend the account by disabling its `authenticate` capability. While suspended, no
account credential is accepted, including its password, app passwords, API keys and OAuth tokens. Reset the password,
delete untrusted secondary credentials and only then re-enable authentication.

A user who still knows the current password can change it in the Account Manager at `/account` on the public mail
name.

### Remove an account

Export anything the owner needs before deletion, or ensure a suitable pre-deletion backup snapshot exists. Delete the
account under **Management › Directory › Accounts**.

Removing the Account object immediately removes its credentials, prevents sign-in and revokes shares it granted. A
background task then removes its aliases from use and deletes its mailboxes, messages, calendars, address books,
files, Sieve scripts, search index, public keys, masked addresses and OAuth grants. No separate alias or message
cleanup is required, and its addresses can subsequently be reused.

Before deleting an account with the System Administrator role, ensure another administrator account remains. The
separate `admin` recovery credential is not listed among those accounts.

## Thunderbird setup card

Automatic setup uses the `autoconfig` and `autodiscover` records and their certificates. Enter the full email address
and account password. Automatic discovery advertises IMAP on 993 and SMTP submission on 465.

For manual setup:

| Setting | Value |
|---|---|
| Login | The account's full email address |
| Password | The account password, or an app password when the account uses two-factor authentication |
| Authentication | Password authentication, not OAuth |
| IMAP server | The public `mail` name for the fleet domain, port **993**, **SSL/TLS** |
| SMTP server | The same name, port **465**, **SSL/TLS** |
| Alternative SMTP server | The same name, port **587**, **STARTTLS** |
| SMTP authentication | Required; use the same login and password |

Port 25 is for server-to-server mail, not client submission. Port 587 starts without implicit encryption and upgrades
with STARTTLS; it is available for manual configurations but is not advertised by automatic discovery.

Android's battery saver, or a restricted/optimized per-app battery setting, can suspend Thunderbird and drop its
held-open IMAP IDLE connection. Background fetching and push then stop until Android lets the app run again. For
reliable background mail:

- set Thunderbird's app battery usage to **Unrestricted**, or exclude it from battery optimization;
- allow background activity;
- keep Thunderbird's notifications allowed, including the notification associated with its foreground sync service;
- when battery saver is enabled, exempt Thunderbird if the device provides such an exemption.

The exact menu names vary between Android versions and vendor skins.

## DKIM keys and DNS

Two active DKIM signers are declared, with fixed selectors `ed25519` and `rsa`. Always generate new key pairs; never
import a previous private key.

The Ed25519 secret accepts a PEM or bare-base64 PKCS#8 key. The RSA secret must contain a PEM PKCS#1 or PKCS#8 key;
bare base64 is not accepted for RSA. PEM for both keeps the two secrets consistent.

### Issue or rotate both keys

Use a private temporary directory on an admin workstation:

```sh
umask 077
workdir=$(mktemp -d)
openssl genpkey -algorithm ed25519 -out "$workdir/ed25519.pem"
openssl genrsa -out "$workdir/rsa.pem" 2048
```

On a new installation, install both secrets before Stalwart's first start. For either installation or rotation:

1. From the fleet repository root, edit both files in the mail host's secret directory:

   ```sh
   read -rp 'Mail host directory under secrets/: ' MAIL_HOST
   (
     cd secrets
     agenix -e "${MAIL_HOST}/mail-dkim-ed25519.age"
     agenix -e "${MAIL_HOST}/mail-dkim-rsa.age"
   )
   ```

   Put the complete corresponding PEM document in each, including its `BEGIN` and `END` lines.
2. Deploy both secrets.
3. Load the credentials and provision their signer objects on the mail host:

   ```sh
   sudo systemctl restart stalwart.service
   ```

4. Immediately publish both new DKIM TXT records as described below.
5. Remove the temporary private-key directory after the DNS and signing checks succeed:

   ```sh
   rm -rf -- "$workdir"
   unset MAIL_HOST
   ```

Because the selectors remain unchanged and DNS is manual, there is no gap-free rotation order. After the restart and
before DNS is updated, new signatures use the new keys while receivers still see the old public keys, so DKIM
verification can fail. Perform the restart and DNS update back to back. DMARC can still pass through aligned SPF during
that interval.

### Publish and maintain DNS

Stalwart generates the zone records but does not change the DNS provider. In the web admin, open **Management ›
Domains › Domains**, open the served domain's menu and choose **View Zone File**. Use that current zone file, rather
than an old copy or a record written down elsewhere, when publishing or checking records.

Maintain these groups at the DNS provider:

- the MX and SPF records for the domain apex and public mail name;
- the `ed25519._domainkey` and `rsa._domainkey` TXT records, taking each current public `p=` value from the zone file;
- the `_dmarc` TXT record, whose aggregate reports go to the domain's `postmaster` address;
- the `autoconfig` and `autodiscover` CNAME records used by client discovery;
- the `mta-sts` CNAME and `_mta-sts` TXT records;
- the `_smtp._tls` TXT record, whose TLS reports also go to `postmaster`;
- the generated SRV and automatic-configuration records for services this host actually provides.

The generated zone can include defaults for which this configuration has no listener. In particular, do not publish a
POP3S/995 service record: this host provides no POP3 listener.

The RSA DKIM value is longer than one DNS character string may hold. Keep it one TXT record and split its value into
multiple quoted strings if the DNS interface requires that; do not create several independent DKIM TXT records.

These values change and require another manual DNS update:

- either DKIM public key after a key rotation;
- the `_mta-sts` TXT `id` whenever the policy's mode, MX hosts or maximum age changes;
- the automatic-configuration digest whenever its published document changes.

Stalwart does not generate address records for the public mail name. Maintain its A/AAAA records manually; give the
name its own address record even where a wildcard exists, because any other record at that name ends wildcard
coverage. Maintain any desired apex address records separately too. Ask the public address's provider to keep its
reverse DNS pointing to the public mail name.

Check published answers through one of the host's configured resolvers:

```sh
read -rp 'Served domain: ' DOMAIN
read -rp 'Resolver address: ' RESOLVER

dig +short @"$RESOLVER" MX "$DOMAIN"
dig +short @"$RESOLVER" TXT "_dmarc.${DOMAIN}"
dig +short @"$RESOLVER" TXT "ed25519._domainkey.${DOMAIN}"
dig +short @"$RESOLVER" TXT "rsa._domainkey.${DOMAIN}"
dig +short @"$RESOLVER" TXT "_mta-sts.${DOMAIN}"
unset DOMAIN RESOLVER
```

## Reports and MTA-STS

Create a `postmaster` account at the served domain and attach `dmarc` to it as an alias. Equivalent existing accounts
or aliases also work, but both addresses must exist: intercepting reports does not make an otherwise unknown address
acceptable to SMTP.

Stalwart parses reports sent to those addresses and does not forward them into the mailbox. Read them in the web admin:

- **Management › Reports › Inbox › DMARC**
- **Management › Reports › Inbox › TLS**
- **Management › Reports › Inbox › ARF**

Received reports are read-only records of other servers' observations; they can be viewed or deleted. They are retained
for 30 days by default. Routine reports raise no alert. A DMARC report containing SPF/DKIM failures or a TLS report
containing warnings triggers the configured webhook and posts an alert through the importing host's alert module.
Aggregate DMARC reports and TLS reports of our own are not sent.

### MTA-STS operation

The policy is served at `/.well-known/mta-sts.txt` on the `mta-sts` name. It uses STS version 1, testing mode, the
configured mail exchanger and a one-week maximum age.

Testing mode asks sending servers to report failures but still deliver; it does not itself reject incoming mail. With
manual DNS management, every policy change also requires copying the newly generated `_mta-sts` TXT `id` from the zone
file to the DNS provider.

For outbound mail, Stalwart retrieves and applies recipients' MTA-STS policies. Policies in testing mode never prevent
delivery. Under an enforced policy, an unauthorized MX host or a host without STARTTLS is a permanent delivery failure;
a TLS handshake or certificate failure is temporary and is retried until the message's three-day queue lifetime ends.

Use the web admin's outbound queue, delivery history and delivery tests to inspect delivery. Relevant journal events
include `mta-sts.policy-fetch-error`, `mta-sts.invalid-policy` and `mta-sts.not-authorized`.

The `mail-spam-rules.timer` schedules a spam-rule refresh every day, catching up after downtime. If the upstream
download is unavailable, the installed rules and local mail service continue unchanged. The web admin always reads its
bundle from the package, including after an explicit update request, and Pyzor remains disabled.

## State and nightly backup

The backed-up service state is `/var/lib/stalwart`. Its RocksDB store holds accounts, messages and metadata, blobs,
indexes, the outbound queue, reports and provisioned configuration objects. `/var/cache/stalwart` is regenerable,
certificates are issued again, and logs remain in the journal.

Immediately before each nightly backup, the backup preparation unit:

1. stops `stalwart.service`;
2. replaces `/var/backup/stalwart` with a preserved-ownership copy of the stopped store;
3. starts `stalwart.service` again, including when the copy fails.

Only `/var/backup/stalwart` is registered with the backup, and that staged copy is removed after the backup. Copying
the live RocksDB directory directly is not a valid backup. Sending servers retry while Stalwart is stopped, so their
messages arrive late rather than bouncing; mail clients reconnect.

## Restore mail

Follow the [common backup restore procedure](../restic-backup/README.md) for repository access, credential recovery and the
temporary address mapping when DNS is unavailable. Then use this mail-specific procedure on the mail host as root.

1. **Select a snapshot from before the loss.** Never substitute `latest`, which may already contain the damage.

   ```sh
   restic-nightly snapshots
   read -r -p 'Snapshot ID from before the loss: ' snapshot
   ```

2. **Restore only the stopped-store copy into staging and inspect it.**

   ```sh
   staging=$(mktemp -d)
   restic-nightly ls "$snapshot"
   restic-nightly restore "$snapshot" \
     --target "$staging" \
     --include /var/backup/stalwart
   test -d "$staging/var/backup/stalwart/db"
   ```

3. **Stop Stalwart and put back the complete directory.** Keep the current directory aside until verification has
   passed.

   ```sh
   systemctl stop stalwart.service
   previous="/var/lib/stalwart.before-restore.$(date +%s)"
   mv /var/lib/stalwart "$previous"
   cp -a "$staging/var/backup/stalwart" /var/lib/stalwart
   chown -R stalwart:stalwart /var/lib/stalwart
   ```

   If the copy fails, the stopped live directory remains at `$previous` and the restored copy remains under
   `$staging`; do not start Stalwart against a partial directory.

4. **Start Stalwart and provisioning.**

   ```sh
   systemctl start stalwart.service
   systemctl --no-pager --full status stalwart.service stalwart-provision.service
   ```

   Provisioning restores the Nix-managed objects to their declared values. It has no Account object set to reconcile,
   so it does not delete manually created accounts present in the restored store. Accounts and changes made after the
   selected snapshot are naturally absent.

5. **Verify the data before discarding the replaced directory.** Sign in as a restored account, open a mailbox and
   several messages with attachments, and run a search. A complete directory-copy restore includes the search index;
   no reindex is required. Also check the outbound queue and confirm that the current DKIM and certificate objects
   were provisioned.

6. **Clean up only after those checks pass.**

   ```sh
   rm -rf -- "$previous" "$staging"
   ```

   Remove any temporary `/etc/hosts` entry added for repository access. Do not restore old ACME certificates; issue
   current certificates normally if the machine does not already have them.

The upstream guide for this kind of stopped RocksDB directory copy is
[Backup and restore](https://stalw.art/docs/management/backup/).
