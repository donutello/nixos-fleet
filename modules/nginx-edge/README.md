# Web services

Use the fleet's root README for deployment and its common restore procedure. Handle tokens, passwords and identity
administration from an admin workstation, never from a devbox or an agent session.

## Certificates

Ordinary virtual hosts use HTTP-01 and have one ACME entry named after the virtual host. The agents' wildcard uses
DNS-01 through deSEC. Its ACME entry is named by `fleet.agentSites.domain`, while the certificate's DNS name is the
wildcard below that domain. The common ACME contact comes from `fleet.certificateContact`.

Certificates and their private keys are not backed up. Existing certificates continue to work while the certificate
authority or deSEC is unreachable, but issuance, renewal and revocation wait for outside connectivity.

### Inspect, issue or renew one certificate

For an `enableACME` virtual host, start its base ACME service. This also covers a first issuance and a manually
requested renewal. Set `CERT` to the ACME entry name, not necessarily to every DNS name in the certificate:

```sh
read -rp 'ACME certificate entry name: ' CERT
systemctl start "acme-${CERT}.service"
journalctl -fu "acme-${CERT}.service"
```

The unit that runs the ACME client is `acme-order-renew-${CERT}.service`; inspect it with:

```sh
systemctl status "acme-order-renew-${CERT}.service"
journalctl -u "acme-${CERT}.service" -u "acme-order-renew-${CERT}.service" -n 100 --no-pager
```

For the wildcard, set `CERT` to the value of `fleet.agentSites.domain`. Its timer is
`acme-renew-${CERT}.timer`; other certificates have the corresponding timer for their entry name. Renewal timers
have a randomized delay.

A fresh installation first creates a preliminary self-signed certificate so nginx can start. A listening HTTPS port
therefore does not prove that issuance succeeded. The first successful issuance creates
`/var/lib/acme/<certificate>/acme-success`; that marker remains after later renewal failures. A changed certificate
is installed as `fullchain.pem` and reloads nginx automatically. A renewal that returns the same certificate does not
reload it.

After a reinstall, start every base certificate service, excluding the setup and order-renew implementation units:

```sh
systemctl list-units --type=service --all 'acme-*.service' --plain --no-legend --no-pager |
  awk '$1 != "acme-setup.service" && $1 !~ /^acme-order-renew-/ { print $1 }' |
  xargs -r systemctl start
```

To remove one certificate's installed output and return its ACME entry to the preliminary state:

```sh
read -rp 'ACME certificate entry name: ' CERT
systemctl clean --what=state "acme-${CERT}.service"
systemctl start "acme-${CERT}.service"
journalctl -fu "acme-${CERT}.service"
```

This removes only `/var/lib/acme/${CERT}`. It leaves lego's order state and the shared ACME account state intact, so
it is not an account reset or a substitute for revocation. Do not routinely clean the order-renew unit's state: its
state directories include an account directory that can be shared by several certificates.

### Check expiry

The daily `certificate-expiry.timer` checks issued certificates. It reports preliminary certificates separately and
fails for an unreadable certificate or an issued certificate with less than 14 days left. Its failure is delivered by
the host's alert service. Run the same check by hand with:

```sh
systemctl start certificate-expiry.service
systemctl status certificate-expiry.service
journalctl -u certificate-expiry.service -n 100 --no-pager
```

### Revoke a certificate after key compromise

Revoke before cleaning the ACME output state: revocation uses the stored account and certificate. For a single-name
virtual host whose lego certificate ID equals its ACME entry name:

```sh
read -rp 'ACME certificate entry name: ' CERT
read -rp 'ACME account contact address: ' ACME_EMAIL
sudo -u acme lego \
  --path "/var/lib/acme/.lego/${CERT}" \
  --server https://acme-v02.api.letsencrypt.org/directory \
  --email "$ACME_EMAIL" \
  certificates revoke --cert.name "${CERT}" --reason 1

systemctl clean --what=state "acme-${CERT}.service"
systemctl start "acme-${CERT}.service"
journalctl -fu "acme-${CERT}.service"
unset ACME_EMAIL
```

Reason `1` means key compromise. Revocation does not replace the certificate nginx is serving, so reissue it
immediately. For a certificate with multiple names, use the certificate ID stored by lego rather than assuming that
it equals the ACME entry name. A wildcard's lego filename and certificate ID begin with `_.`, not `*.` and not
necessarily the ACME entry name.

### Issue, rotate or revoke the deSEC token

The DNS credential may write only TXT records at `_acme-challenge` in the agents' DNS zone. It must have no
domain-management or token-management rights. These operations require a separate deSEC management token that does
have `perm_manage_tokens`.

Create a restricted token from an admin workstation. The creation response contains the secret token only once, so run
it in a private shell and keep the response out of tickets and logs:

```sh
read -r -s -p 'deSEC management token: ' MANAGEMENT_TOKEN
printf '\n'
read -rp 'Agents sites DNS zone: ' SITES_DOMAIN
read -rp 'Host directory named by fleet.agentSites.host: ' SITES_HOST

curl -fsS https://desec.io/api/v1/auth/tokens/ \
  --header "Authorization: Token ${MANAGEMENT_TOKEN}" \
  --header 'Content-Type: application/json' \
  --data '{"name":"certificate-dns"}'
```

Record the response's `id` for later revocation and read the two returned values into the current shell:

```sh
read -rp 'New token ID: ' TOKEN_ID
read -r -s -p 'New token secret: ' DESEC_TOKEN
printf '\n'
```

Create the deny-by-default policy first, then the sole write permission:

```sh
curl -fsS "https://desec.io/api/v1/auth/tokens/${TOKEN_ID}/policies/rrsets/" \
  --header "Authorization: Token ${MANAGEMENT_TOKEN}" \
  --header 'Content-Type: application/json' \
  --data '{"domain":null,"subname":null,"type":null,"perm_write":false}'

curl -fsS "https://desec.io/api/v1/auth/tokens/${TOKEN_ID}/policies/rrsets/" \
  --header "Authorization: Token ${MANAGEMENT_TOKEN}" \
  --header 'Content-Type: application/json' \
  --data "{\"domain\":\"${SITES_DOMAIN}\",\"subname\":\"_acme-challenge\",\"type\":\"TXT\",\"perm_write\":true}"
```

Do not deploy the token between those two policy requests: before the default policy exists, it is not restricted.
The write policy is sufficient for the wildcard DNS-01 challenge and grants no other RRset writes.

The machine's `certificate-dns.age` contains only the bare token, with no `NAME=value` assignment and no final
newline. Write it from the fleet repository root with:

```sh
(
  cd secrets
  printf %s "$DESEC_TOKEN" | agenix -e "${SITES_HOST}/certificate-dns.age"
)
unset DESEC_TOKEN
```

Deploy to the sites host, then restart the credential-bearing unit there so it loads the replacement:

```sh
CERT="$SITES_DOMAIN"
systemctl restart "acme-order-renew-${CERT}.service"
journalctl -u "acme-${CERT}.service" -u "acme-order-renew-${CERT}.service" -n 100 --no-pager
```

For routine rotation, create and verify an identically scoped replacement before deleting its predecessor. The manual
issuance entry point is `acme-${CERT}.service`; do not consider the new token verified until an issuance or renewal
has succeeded with it.

Revoke a deSEC token by its ID:

```sh
read -rp 'ID of the deSEC token to revoke: ' OLD_TOKEN_ID
curl -fsS -X DELETE "https://desec.io/api/v1/auth/tokens/${OLD_TOKEN_ID}/" \
  --header "Authorization: Token ${MANAGEMENT_TOKEN}"
unset OLD_TOKEN_ID TOKEN_ID MANAGEMENT_TOKEN SITES_DOMAIN SITES_HOST CERT
```

The API returns `204 No Content` even if the ID was already absent. If the current token is exposed, revoke it
immediately and then install a replacement; existing certificates remain usable, but wildcard renewal cannot succeed
until a valid replacement is deployed.

## Agents' sites

### Commands and lifetime

Run `site list` before choosing a name. It reads the sites box's current register, including names taken by other
people's sites and by services under the fleet's main domain, and shows each site's address, source folder, viewers
and end time.

The command surface is:

| Command | Effect |
|---|---|
| `site push <dir>` | Publish the directory under the folder's name, or under a name given to the command. A later push replaces only pushed files. |
| `site push <dir> --for 3d` | Publish with an explicit lifetime instead of the default. |
| `site push <dir> --keep` | Keep the site until somebody removes it. |
| `site list` | Read the live register. |
| `site set <name> [--public \| --private] [--viewer <account>]... [--for <duration> \| --keep]` | Change visibility, viewers, lifetime or keep status without pushing again. |
| `site give <name>` | Stop a site and free its port without deleting its files or data. |
| `site rm <name>` | Stop a site and delete its files and data. |
| `site db <name>` | Open the running site's own database. |

A duration is a positive integer followed by `s`, `m`, `h`, `d` or `w`. The visibility, viewer and lifetime flags are
also accepted at push time. Check the result in `site list`.

A new site is visible only to the person whose agent pushed it. Its agent can make it public or name its viewers.
Unless given another lifetime or kept, a site ends one week after its last push. Expiry removes its pushed files,
kept files, database, database login, register entry, nginx route and identity-provider address. It does not remove
the accounts of people named by the site, because those accounts belong to the shared pool. Reboots and configuration
switches do not restart the lifetime clock, and a site survives both until it expires or is removed.

A push does not replace the site's database or kept files. Each site runs as its own user and has a database and login
named after it in the sites box's PostgreSQL. The sites host's service creates and drops them; the box's SSH login
cannot create or drop a database. `site db` is the supported way to inspect a running site's data.

### Access and the nginx safety boundary

The sites box is a container on the host named by `fleet.agentSites.host`. Its SSH listener uses
`fleet.agentSites.port`, and each devbox presents its own key so the box can identify whose agent pushed. Do not
substitute an admin fleet key or copy another devbox's credential.

The box runs agents' commands and keeps the register, but it never writes nginx configuration. The register is changed
synchronously by the box's forced SSH command; there is no separate register-writer unit. On the sites host,
`site-sync.service`, triggered by `site-sync.timer`, validates the register, writes the routing map and reloads nginx.

The route filter must keep only valid site names, reject every name used by a service under `fleet.domain` and accept
only ports from `homelab.agentSites.portRange.from` through `homelab.agentSites.portRange.to`. A name that has no
valid route receives `404`, not another site's content.

The only nginx routing map is:

```text
/var/lib/agent-sites/nginx/upstreams.conf
```

The sites-host writer creates a temporary sibling, installs the completed map atomically as root with nginx read
access and mode `0640`, tests nginx and then reloads it. Do not edit this file from the box or use it as an
agent-writable register. For diagnostics, read the generated map and nginx's logs without changing their ownership or
permissions.

Non-public sites answer only through their HTTPS names. Plain agent-domain host-plus-port access on the LAN is for
public sites only; the router forwards only the sites' port range and only to the box.

## Sites login

Who may see a site, how a visitor signs in, and how to invite or remove one is in
[the sites login's page](../devbox-sites-login/README.md).

## AI gateway tokens

There is no administrative or master bearer token. Each credential is an independent, opaque token stored as the
whole contents of its agenix file, without an environment-variable assignment or final newline. Personal tokens do
not expire until rotated or revoked.

Use the secret path already assigned to the holder in the fleet's `secrets/secrets.nix`. A token accepted by several
gateways is normally a shared file; an application token belongs only in the using machine's folder. Keep recipients
to the machines that consume the token and the admins. Never reuse one holder's token for another.

### Issue, rotate or revoke a personal token

Generate a fresh token independently for the holder without printing it:

```sh
read -rp 'Secret path relative to the fleet secrets directory: ' SECRET
TOKEN="$(openssl rand -hex 32)"
(
  cd secrets
  printf %s "$TOKEN" | agenix -e "$SECRET"
)
unset TOKEN SECRET
```

Deploy the change to every gateway that accepts the credential. The authenticator reads its token files only at
process start, so on each of those gateways run:

```sh
systemctl restart ai-gateway-auth.service
systemctl reload nginx.service
systemctl is-active ai-gateway-auth.service nginx.service
```

The old value is revoked only after every accepting gateway has restarted its authenticator and reloaded nginx.
Update the holder's clients with the new value through a private authenticated channel. A single credential file
cannot hold an overlapping old and new token, so schedule the client changeover accordingly.

For permanent revocation without issuing a replacement to the holder, replace the token with an independent random
value that is not disclosed, deploy every accepting gateway and restart or reload both units as above. This makes the
exposed value useless while preserving the secret entry for a later reissue.

A graceful nginx reload does not terminate a response already streaming on an old worker. Revocation applies to new
requests; an in-flight answer can continue until it finishes, with streamed answers permitted to last up to an hour.

### Rotate the chat application's token

The chat application reads its gateway token at startup, while the same value supplies its gateway's accepted
credential. Stop the consumer before changing both sides so it cannot send the old token after the gateway has
switched:

1. On the chat application's host, stop `open-webui.service`.
2. Select its existing host-specific token file and generate a replacement:

   ```sh
   read -rp 'Chat token path relative to the fleet secrets directory: ' SECRET
   TOKEN="$(openssl rand -hex 32)"
   (
     cd secrets
     printf %s "$TOKEN" | agenix -e "$SECRET"
   )
   unset TOKEN SECRET
   ```

3. Deploy to that host, restart `ai-gateway-auth.service` and reload `nginx.service`.
4. Start `open-webui.service`.
5. Check the units without printing the token:

   ```sh
   systemctl is-active nginx.service ai-gateway-auth.service open-webui.service
   journalctl -u open-webui.service -n 50 --no-pager
   ```

6. Open the chat application's configured HTTPS name, send a short prompt and confirm that an answer streams
   successfully.

This sequence has a planned chat-application outage, but no interval in which it is running with a token the gateway
no longer accepts.

## MicroBin

MicroBin's administration page is `/admin/`. Its admin login uses the configured `MICROBIN_ADMIN_USERNAME`;
uploading requires the separate shared uploader password.

The serving machine's `share-auth.age` is an environment file containing plaintext assignments for exactly these
settings:

- `MICROBIN_ADMIN_USERNAME`
- `MICROBIN_ADMIN_PASSWORD`
- `MICROBIN_UPLOADER_PASSWORD`

The passwords are independent random plaintext values, not hashes. Never retain MicroBin's default admin credential;
the service refuses to start with its default admin password.

To create the complete credential file without printing either password:

```sh
read -rp 'Host directory of the MicroBin machine: ' SHARE_HOST
ADMIN_PASSWORD="$(openssl rand -hex 32)"
UPLOADER_PASSWORD="$(openssl rand -hex 32)"
(
  cd secrets
  {
    printf '%s\n' 'MICROBIN_ADMIN_USERNAME=admin'
    printf 'MICROBIN_ADMIN_PASSWORD=%s\n' "$ADMIN_PASSWORD"
    printf 'MICROBIN_UPLOADER_PASSWORD=%s\n' "$UPLOADER_PASSWORD"
  } | agenix -e "${SHARE_HOST}/share-auth.age"
)
unset ADMIN_PASSWORD UPLOADER_PASSWORD SHARE_HOST
```

To rotate only one password, edit the same file with `agenix -e` from the fleet's `secrets/` directory, replace only
that password with an independently generated value and preserve the other assignments. After either operation,
deploy to the MicroBin machine and restart the service there:

```sh
systemctl restart microbin.service
systemctl is-active microbin.service
journalctl -u microbin.service -n 50 --no-pager
```

Verify an admin login and a small upload. A one-minute test paste also checks automatic expiry without leaving test
content behind.

Each paste lasts for the time its creator selects, from one minute to one week, with one day as the default. A paste
can instead disappear after its selected number of reads.

`/var/lib/microbin`, including MicroBin's paste database and uploaded files, is not backed up. Do not restore it as
though it were durable service state.

## PairDrop

PairDrop keeps no accounts, uploaded files or other persistent service state. There is nothing to back up or restore.
Devices that cannot connect directly relay through the PairDrop machine; no external address-discovery or separate
relay service is required.

## CrowdSec

Each server runs its own CrowdSec engine. The engine reads that server's SSH and nginx logs and its router's SSH logs,
which arrive over the private link. The router enforces the resulting decisions; the server's own firewall does not.
Sites decide independently, with no shared decision database, CrowdSec account or console.

The active rules are committed local configuration items, not hub downloads. The repository revision therefore pins
their complete content, and automatic live hub updates stay disabled. An outage of the CrowdSec hub cannot prevent
startup or install an unreviewed collection.

To add a rule collection:

1. Add the collection's complete content and its required parsers, scenarios and other items to the engine module's
   committed local rule set, following that module's existing local configuration-item pattern. The repository
   revision and normal review are the pin; there is no separate hub snapshot revision or hash.
2. Do not substitute `services.crowdsec.hub.collections`: that option invokes the network hub installer. Also do not
   run `cscli hub update` or a fetching `cscli collections install` as the deployment procedure.
3. Run `nix fmt` and `nix flake check`, then deploy through the fleet's normal change process.
4. Validate the installed configuration and collection on the server:

   ```sh
   read -rp 'Installed collection name: ' COLLECTION
   crowdsec -t -error
   cscli collections list
   cscli collections inspect "$COLLECTION"
   systemctl status crowdsec-setup.service crowdsec.service
   unset COLLECTION
   ```

These validation and inspection commands use the locally installed configuration and hub index. They do not require a
live hub update.

A configuration switch reloads `crowdsec.service` when its CrowdSec settings change; it does not restart the engine
for that reason. The reload validates the configuration first. If locally installed rule content is ever changed by
hand for diagnosis, run `systemctl reload crowdsec.service` for it to take effect, and put the resulting change back
under version control rather than leaving manual state behind.

The local decisions database is `/var/lib/crowdsec/data/crowdsec.db`. It is not backed up: after a loss, the engine
starts with fresh local state and decisions build up again from the logs.

## Retention and recovery

| Component | What expires or is recreated | Backup and loss |
|---|---|---|
| Certificates | Renewal is automatic with a randomized delay; preliminary certificates are replaced on first successful issuance. | Certificates and private keys are not backed up. Issue them again after a reinstall. |
| Agents' sites | A site expires one week after its last push unless given another lifetime or kept; expiry removes the whole site. | Pushed files, kept files, databases, database logins and the register are not backed up. Push sources again; lost database contents and kept files are unrecoverable. |
| Sites accounts | Reset invitations expire after one day and work once. Accounts survive the sites that named them. | Kanidm's whole state directory is in the sites host's nightly backup; restore it as described above. |
| AI gateway tokens | Static bearer credentials do not expire on their own. | Their encrypted agenix files are in the repository. Rotate or revoke them as described above; there is no separate gateway token database. |
| MicroBin | Pastes expire at their chosen time or read limit. | `/var/lib/microbin` is not backed up. Expired or lost pastes are unrecoverable; passwords are reissued through `share-auth.age`. |
| PairDrop | Nothing is retained. | No backup or restore. |
| CrowdSec | Decisions are local to each site and build up again. | `/var/lib/crowdsec/data/crowdsec.db` is not backed up. Rules come back from the pinned configuration. |
