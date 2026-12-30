# VPN exit

The exit host runs the Hysteria2 entrance and the VLESS-over-XHTTP origin for the CDN route. This file covers a
provider supplied Debian installation, manually deployed changes, the two CDN resources, client credentials, usage
records and recovery. A fleet's host configuration supplies its own addresses, administrator accounts, disk layout
and first-boot conversion details.

The provider's panel and billing may require international connectivity. If that connectivity remains cut past a
payment date, the VPS is unavailable until connectivity returns.

## Identity, host options and secrets

Create a replacement identity only for a new installation or when no usable identity remains. Routine secret edits
do not change it.

```sh
read -r -p 'Exit host name: ' HOST
identity_dir=$(mktemp -d)
ssh-keygen -t ed25519 -N '' -f "$identity_dir/agenix_ed25519"
cat "$identity_dir/agenix_ed25519.pub"
```

Put that public key in the host's `fleet.hostIdentities` entry, keep the private key out of the repository, and
install it as `/etc/ssh/agenix_ed25519` with mode `0600`. Follow the fleet's secrets runbook to create or edit the
secrets from an administrator's fleet key. Their recipient rules and creation notes belong in its
`secrets/secrets.nix`:

| Secret below the host's secret directory | Contents |
|---|---|
| `cdn-path.age` | A slash followed by 16 random lowercase letters or digits, with no trailing newline. |
| `cdn-user.age` | A JSON array of `{name, id}` objects, with a random UUID per user and names aligned with the Hysteria2 users. |
| `hysteria-key.age` | The PEM private key of the self-signed Hysteria2 certificate. Generate the certificate valid until 2036. |
| `hysteria-obfs.age` | The bare obfuscation password, with no trailing newline. |
| `hysteria-user.age` | A JSON array of `{name, password}` objects. Each password is the user name, a colon and an independent random secret; include the entrance's `proxy` user and the numbered household users. |
| `warp-key.age` | The WARP account's WireGuard private key, with no trailing newline. |

The host configuration must also set:

- `vpnExit.certificate` to the public certificate. Clients pin its SHA-256 fingerprint through
  `fleet.vpn.upstreamCertificatePinSha256`; only the private half is secret.
- `vpnExit.warp.addresses` to the IPv4 and IPv6 addresses assigned to its WARP registration.
- `vpnExit.warp.peerPublicKey` to the public key of its WARP peer.
- `fleet.vpn.usagePublicKey` to the public half of the entrance host's usage-reading key.

## Convert a provider's Debian installation

Use this procedure only where the provider supplies neither an ISO nor a custom-image facility. The host
configuration must preserve the provider's boot and network arrangement; do not run disko or reformat a disk whose
layout belongs to the provider.

NixOS 26.11 does not itself read `/etc/NIXOS_LUSTRATE` or move the old distribution to `/old-root`. If the conversion
needs either, the host configuration must provide an initrd service for it and preserve the identity and SSH host
keys there. Do not reboot into a converted system until that service is present and has been rehearsed.

Until the bootloader is installed, the steps can be undone and Debian continues serving. After that point, a network
or boot mistake requires the provider's console. Rehearse the conversion on a spare VPS from the same provider
before converting the production address.

Start from an up-to-date checkout containing the new identity and sealed secrets, then build locally:

```sh
nix flake check
nix build ".#nixosConfigurations.${HOST}.config.system.build.toplevel" --out-link result
```

On the Debian installation, create swap for the copy and activation and install Nix:

```sh
sudo fallocate -l 2G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile

sudo apt-get update
sudo apt-get install -y xz-utils
curl -L https://nixos.org/nix/install | sh -s -- --daemon --yes
echo "trusted-users = root $USER" | sudo tee -a /etc/nix/nix.conf
sudo systemctl restart nix-daemon
```

Back in the checkout on the administrator's machine, copy the built closure and identity. The absolute
`remote-program` is necessary because a non-interactive Debian SSH session does not have Nix in `PATH`.

```sh
read -r -p 'VPS address or host name: ' TARGET
read -r -p 'Debian sudo login: ' ADMIN
RESULT=$(readlink -f ./result)

nix copy --no-check-sigs \
  --to "ssh-ng://${ADMIN}@${TARGET}?remote-program=/nix/var/nix/profiles/default/bin/nix-daemon" \
  ./result
scp "$identity_dir/agenix_ed25519" "${ADMIN}@${TARGET}:/tmp/agenix_ed25519"
```

Install the copied system and identity. Preserve the SSH host keys through the host configuration's first-boot
conversion service rather than relying on platform lustration support.

```sh
ssh -t "${ADMIN}@${TARGET}" "sudo RESULT='$RESULT' bash -s" <<'EOF'
set -euo pipefail
install -m 600 /tmp/agenix_ed25519 /etc/ssh/agenix_ed25519
rm /tmp/agenix_ed25519
nix-env -p /nix/var/nix/profiles/system --set "$RESULT"
touch /etc/NIXOS
mv /boot /boot.debian
NIXOS_INSTALL_BOOTLOADER=1 /nix/var/nix/profiles/system/bin/switch-to-configuration boot
EOF
```

Do not reboot unless the final command completed successfully: it writes the bootloader, after which Debian no
longer boots. Reboot, log in with an administrator's fleet key, and check the converted host:

```sh
ssh -t "${ADMIN}@${TARGET}" sudo reboot
read -r -p 'Fleet administrator login on the exit host: ' FLEET_ADMIN
ssh "${FLEET_ADMIN}@${TARGET}" \
  'systemctl --failed; systemctl is-active xray; ss -uanp | grep 20000'
```

`systemctl --failed` must produce no failed units, Xray must be active, and UDP 20000 must be listening. Run the CDN
probe below as well. After clients work, remove the old distribution through the host's conversion procedure and
delete the temporary private identity from the administrator's machine:

```sh
rm -rf "$identity_dir"
```

## Deploy a change

This host has no nightly update: evaluating a fleet is not practical on a small VPS. After a lock update or any
merged change that touches it, deploy from a fresh, up-to-date checkout. Evaluation and building stay on the
administrator's machine; only the result is copied to the VPS.

```sh
nix flake check
nixos-rebuild switch --flake ".#${HOST}" \
  --target-host "${FLEET_ADMIN}@${TARGET}" --sudo
```

Do not add `--build-host`: its absence keeps evaluation and building local. After every deployment, check the units
and listeners, then complete a real request through the CDN entrance. A running Xray process alone does not prove
that the CDN, origin, WARP outbound and remote destination still work.

```sh
ssh "${FLEET_ADMIN}@${TARGET}" \
  'systemctl --failed; systemctl is-active xray; ss -uanp | grep 20000'
```

## Probe through a CDN entrance

Use `sing-box` from `pkgs.homelab.sing-box-xhttp` on the administrator's machine; the release-channel client has no
XHTTP transport. The following starts an ephemeral local SOCKS listener, sends one foreign HTTPS request through
the selected CDN and the exit host, and then removes the credentials.

Set the endpoint fields for the resource being tested:

```sh
# Yandex Cloud CDN:
CDN_SERVER=$CDN_NAME
CDN_SNI=$CDN_NAME
CDN_HOST=$CDN_NAME

# Gcore, instead of the three assignments above:
CDN_SERVER=gcore.com
CDN_SNI=gcore.com
CDN_HOST=$GCORE_RESOURCE_NAME
```

Read the UUID and path from the matching client credential without putting them in shell history, and choose a
foreign HTTPS page known to return a successful status:

```sh
read -r -s -p 'CDN user UUID: ' CDN_UUID; echo
read -r -s -p 'XHTTP path, including its leading slash: ' CDN_PATH; echo
read -r -p 'Foreign HTTPS test URL: ' PROBE_URL

umask 077
probe_dir=$(mktemp -d)
jq -n \
  --arg uuid "$CDN_UUID" \
  --arg server "$CDN_SERVER" \
  --arg sni "$CDN_SNI" \
  --arg host "$CDN_HOST" \
  --arg path "$CDN_PATH" \
  '{
    log: {level: "warning"},
    inbounds: [{
      type: "socks",
      tag: "probe",
      listen: "127.0.0.1",
      listen_port: 1080
    }],
    outbounds: [{
      type: "vless",
      tag: "cdn",
      server: $server,
      server_port: 443,
      uuid: $uuid,
      tls: {
        enabled: true,
        server_name: $sni,
        utls: {enabled: true, fingerprint: "chrome"}
      },
      transport: {
        type: "xhttp",
        mode: "packet-up",
        host: $host,
        path: $path
      }
    }],
    route: {final: "cdn"}
  }' > "$probe_dir/config.json"

sing-box run -c "$probe_dir/config.json" &
probe_pid=$!
trap 'kill "$probe_pid" 2>/dev/null || true; rm -rf "$probe_dir"' EXIT
sleep 2
curl -fsS --max-time 30 --proxy socks5h://127.0.0.1:1080 \
  -o /dev/null -w 'HTTP %{http_code}\n' "$PROBE_URL"
```

A zero exit status and successful HTTP status constitute a passing probe. Failure is not a reason to accept the
deployment: restore the previous route or configuration and investigate the failing leg. Finish with:

```sh
kill "$probe_pid"
wait "$probe_pid" 2>/dev/null || true
rm -rf "$probe_dir"
trap - EXIT
unset CDN_UUID CDN_PATH
```

## Yandex Cloud CDN

Yandex Cloud CDN is the default once its checks pass. Its resource and certificate are managed outside Nix. Choose a
public FQDN and keep the exit's origin address available while performing these steps:

```sh
read -r -p 'Public Yandex CDN FQDN: ' CDN_NAME
read -r -p 'Exit host IPv4 address: ' EXIT_IPV4
```

1. In Certificate Manager, request a Let's Encrypt certificate for `CDN_NAME`, in the same cloud folder as the CDN
   resource. Choose DNS ownership verification and add exactly one delegation record, using the certificate ID shown
   by Certificate Manager:

   ```text
   _acme-challenge.${CDN_NAME} CNAME ${CERTIFICATE_ID}.cm.yandexcloud.net.
   ```

   The CNAME delegation avoids repeating a TXT validation every 60 days. Do not put other records on the
   `_acme-challenge` name.

2. Create the CDN resource with `EXIT_IPV4` as its origin and HTTPS as the origin protocol. Yandex's CDN reaches
   origins over IPv4 only. Set the Host header to `CDN_NAME` and use the same custom SNI name if the origin settings
   request one. The origin must answer without a redirect and begin its response within five seconds.

   Leave CDN caching disabled. GET is available by default; ask Yandex support to enable POST for XHTTP before
   switching traffic. GET, HEAD and OPTIONS requests cannot carry a body.

   Select the Certificate Manager certificate as the resource's client-facing certificate. The edge then presents a
   publicly trusted certificate for `CDN_NAME`; clients need no certificate pin on this route.

3. Copy the generated `topology.gslb.yccdn.ru` name from the resource's DNS settings and point the public name at it:

   ```text
   ${CDN_NAME} CNAME ${YANDEX_GSLB_NAME}
   ```

   Do not use an ANAME record for content distribution.

4. Verify both an ordinary request and a long-lived XHTTP stream. If POST cannot be enabled, Yandex rejects the
   origin's certificate, or its five-second origin rule breaks the streams, keep Gcore active until the problem is
   fixed.

### Yandex's edge allowlist

Yandex publishes its origin-facing ranges at `https://tech.cdn.yandex.net/prefixes/yc.json`. Extract the IPv4
ranges with:

```sh
curl -fsS https://tech.cdn.yandex.net/prefixes/yc.json \
  | jq -r '.prefixes[] | select(contains(":") | not)'
```

After verifying the response and the ranges, put that IPv4 list in `cdn-edges-yandex.txt` as the committed boot copy
and set:

```nix
vpnExit.yandexEdgeSource = "https://tech.cdn.yandex.net/prefixes/yc.json";
```

The ten-minute refresh accepts the JSON schema above and ignores IPv6 entries. An invalid or empty answer leaves the
previous set in place. Changing the active CDN does not itself change this source or the committed boot ranges.

## Gcore

Gcore is the fallback. Its resource is also managed outside Nix, through the API with a token restricted to CDN work.
Keep its resource name in `GCORE_RESOURCE_NAME`; it is a random label under the operator's domain and is deliberately
not published in DNS:

```sh
read -r -p 'Gcore resource label: ' GCORE_RESOURCE_NAME
```

The resource settings are:

- the exit host's IPv4 address as origin, with `originProtocol: HTTPS`; origin-certificate validation remains off so
  the self-signed Hysteria2 certificate can serve the origin;
- `edge_cache_settings: { enabled: true, value: "0s" }`;
- `allowedHttpMethods: { enabled: true, value: ["GET", "POST"] }`;
- `sslEnabled: true`, with the resource's self-signed certificate uploaded using `validate_root_ca: false`, so the
  edge does not answer that resource name with its default 503 response.

Gcore closes a connection after 30 seconds without origin data and bills both origin-to-edge and edge-to-client
bytes. The committed Gcore networks and ten-minute refresh keep every other source off the exit's TCP 443.

To rotate a Gcore API token, mint its restricted replacement, update the consuming secret, deploy and verify the
consumer, then delete the old token at Gcore. A usage-reporting token is separate from a resource-management token.

## Client links and credentials

Every Hysteria2 user has a same-named CDN UUID. The UUID and XHTTP path remain valid when the CDN vendor changes;
only the server, SNI and HTTP Host fields move. URL-encode userinfo, the path and the remark when constructing a
URI.

For a Hysteria2 client, use the authentication value and obfuscation password from the matching secrets and the pin
from `fleet.vpn.upstreamCertificatePinSha256`:

```text
hysteria2://${HYSTERIA_AUTH_ESC}@${EXIT_ADDRESS}:20000-50000/?obfs=salamander&obfs-password=${OBFS_PASSWORD_ESC}&pinSHA256=${CERTIFICATE_PIN}#${REMARK_ESC}
```

Append `&sni=${TLS_SERVER_NAME}` only where that client's configuration requires a server name. The port range is
the port-hopping band; salamander and the certificate pin must match the exit. The pin is lowercase hexadecimal
SHA-256 over the certificate's DER encoding. Change both ends together if a tested move to gecko is made; Xray
enables gecko through salamander's `packetSize`, while a Hysteria2 URI names it as `obfs=gecko`.

For Yandex, construct the CDN link as:

```text
vless://${CDN_UUID}@${CDN_NAME}:443?encryption=none&security=tls&sni=${CDN_NAME}&fp=chrome&type=xhttp&mode=packet-up&host=${CDN_NAME}&path=${CDN_PATH_ESC}#${REMARK_ESC}
```

For Gcore, use:

```text
vless://${CDN_UUID}@gcore.com:443?encryption=none&security=tls&sni=gcore.com&fp=chrome&type=xhttp&mode=packet-up&host=${GCORE_RESOURCE_NAME_ESC}&path=${CDN_PATH_ESC}#${REMARK_ESC}
```

Here `CDN_PATH_ESC` is the percent-encoded secret path, including its encoded leading slash. On routers, XHTTP links
require the pinned XHTTP-capable sing-box build.

The entrance's equivalent sing-box CDN fragment must use the same UUID and path. For Yandex, set its `server`,
`tls.server_name` and `transport.host` to `CDN_NAME`. For Gcore, set the first two to `gcore.com` and the Host field
to `GCORE_RESOURCE_NAME`.

Hand a client link or rendered client file to its recipient over a private channel. Never commit it, and do not
record who received it or which device holds it.

### Add, revoke or rotate a user

To add a household config, append its `{name, password}` object to `hysteria-user.age` and its same-named
`{name, id}` object to `cdn-user.age`, construct its links, deploy the exit and run the post-deploy checks. Revoke it
by deleting both objects and deploying again; delete any remaining client copy as well.

Rotating a user's Hysteria2 password or CDN UUID follows the same procedure, with the client credential updated in
the same round. Rotating `cdn-path.age` requires every CDN client and the entrance's CDN outbound to receive the new
path. Rotating `hysteria-obfs.age` requires every Hysteria2 client to receive the new password; clients using the old
value cannot connect after the exit switches.

After changing a router's client credential, follow that router's build and deployment procedure from its permitted
deployment host. After changing the entrance's CDN fragment, deploy the entrance from its own checkout.

## Switch the route

Keep Hysteria2 as the everyday route while it works. The CDN route is for Hysteria2 blocking. The exit serves both
entrances continuously; enabling or selecting a CDN is an entrance and router-client decision, not an Xray restart.

Before selecting Yandex, complete its resource, certificate, allowlist, POST and long-stream checks. Before selecting
Gcore, verify its resource and allowlist. Update the entrance's CDN fragment and each affected router link using the
field assignments above, then deploy the entrance, the routers and—when its users, path, certificate or edge lists
changed—the exit. Run the CDN probe after the switch. Returning to Hysteria2 restores those clients' Hysteria2 links
without changing their CDN UUIDs or the XHTTP path.

## Certificate, WARP and usage-key rotation

### Hysteria2 certificate

Issue the replacement self-signed certificate, put its private half in `hysteria-key.age`, point
`vpnExit.certificate` at its public half and update `fleet.vpn.upstreamCertificatePinSha256` to the new SHA-256
fingerprint. Update every client's pin and deploy both ends together. Gcore continues to accept the certificate at
the origin; a Yandex origin-certificate failure keeps that route unavailable.

### WARP

Register a replacement WARP account and obtain its WireGuard private key and assigned IPv4 and IPv6 client addresses.
With `wgcf`, `wgcf register` creates the account and `wgcf generate` writes its WireGuard profile. Store the private
key in `warp-key.age` and replace `vpnExit.warp.addresses` with the addresses assigned to that registration.

The peer endpoint, peer public key, port 2408, MTU 1280, keepalive and Xray's `noKernelTun` setting do not normally
change with account rotation. Deploy and verify the WARP route before retiring the old account. Revoke the old
registration through the registration API's `DeleteSourceDevice` operation for its device ID and token, then discard
the old account file and private key.

### Usage-reading SSH key

The private half of `fleet.vpn.usagePublicKey` is kept as the entrance host's `vpn-usage-ssh.age`, installed as
`/run/agenix/vpn-usage-ssh`. Rotate it without changing the exit's forced-command interface:

1. Create a pair with `ssh-keygen -t ed25519 -N ''`.
2. Replace `fleet.vpn.usagePublicKey` and put the new private half, in OpenSSH format, into the entrance's secret.
3. Commit the public-key and ciphertext changes together and deploy both the entrance and the exit.
4. Verify a read before discarding the old private key:

   ```sh
   ssh -i /run/agenix/vpn-usage-ssh -o BatchMode=yes \
     "vpn-usage@${TARGET}" allowance
   ```

Revoking a leaked pair is the same replacement and deployment. The exit stops accepting the old public key; there is
no external issuer to notify. Host-key pinning is separate and remains unchanged.

## Usage and monthly allowances

Every ten minutes the exit appends Xray's per-user uplink and downlink counters to
`/var/lib/vpn-exit-usage/YYYY-MM.tsv`. CDN users appear with a `-cdn` suffix and are added to their same-named
Hysteria2 user's total. The current allowance state is `/var/lib/vpn-exit-usage/allowance.tsv`, with four fields:
config name, total bytes, applied rate and the month's top-up in bytes.

All Hysteria2 traffic counts as traffic abroad, including its CDN route. The monthly count starts again on the first;
the collector names months in UTC. Rates apply in each direction:

| Total abroad in the month | Rate |
|---|---|
| Less than 128 GB | Full speed |
| 128 GB, up to 144 GB | 1.1 Mbit/s |
| 144 GB, up to 152 GB | 550 kbit/s |
| 152 GB, up to 156 GB | 275 kbit/s |
| 156 GB and above | 137 kbit/s, about 140 kbit/s |

The increments after the allowance are therefore 16 GB, 8 GB and 4 GB. The 1.1 Mbit/s step is YouTube's figure for
480p video. Each fleet administrator's first two household configs and the entrance's `proxy` upstream are exempt
because they carry traffic for more than one config holder.

To give one or more configs more for this month, run on the exit, `all` standing for every config that can be slowed:

```sh
sudo vpn-allowance add CONFIG [CONFIG ...] GB
```

Every step moves later by that much from the next collection on. Top-ups add up and end with the month.

On the entrance host, run:

```sh
sudo vpn-usage-report
sudo vpn-usage-report YYYY-MM
```

The report ranks usage by complete config name, never by name prefix. On the exit host, the same state can be
inspected with:

```sh
sudo cat /var/lib/vpn-exit-usage/allowance.tsv
```

Exempt configs do not appear in that shaping file. WireGuard allowances and Russian-direct traffic are accounted for
on the entrance, not by this module.

Xray does not count requests per user. Gcore's aggregate requests and billed bytes therefore belong to the CDN route
as a whole, with a user's estimated share derived from that user's bytes. Yandex exposes CDN metrics through Yandex
Monitoring rather than Gcore's aggregate-statistics endpoint.

## State, backups and disk loss

Nothing on the exit host is backed up. The repository and administrator-readable age files contain everything needed to
recreate the service. The monthly TSV files and `allowance.tsv` are the only usage history; a lost month is gone, and a
lost allowance file is regenerated only from the surviving current-month counters and top-ups.

If the disk or VPS is lost:

1. Obtain a replacement Debian VPS with the same boot, disk and network arrangement. Use the provider's console for
   any recovery during conversion.
2. Generate a new agenix identity and replace the host's `fleet.hostIdentities` entry. There is no exit-host backup
   from which to recover the old identity or SSH host keys.
3. Re-encrypt every exit secret to the replacement identity using an administrator's fleet key. From the fleet's
   `secrets/` directory:

   ```sh
   key=/absolute/path/to/admin-fleet-key
   for name in \
     cdn-path \
     cdn-user \
     hysteria-key \
     hysteria-obfs \
     hysteria-user \
     warp-key
   do
     EDITOR=: nix run --inputs-from .. nixos-fleet#agenix -- \
       -i "$key" -e "${HOST}/${name}.age"
   done
   ```

   This preserves the underlying credentials, so existing client links remain valid. If an underlying credential was
   compromised rather than merely losing the disk, rotate it as described above instead of only re-encrypting it.

4. Replace the host's `fleet.sshHostKeys` entry with the replacement host's public key, read through a trusted
   console.
5. Merge the identity, recipient and host-key changes, then follow the conversion and deployment procedures. Do not
   create a restic repository for this host.
