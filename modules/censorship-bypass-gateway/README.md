# VPN

The entrance host terminates the named WireGuard configs. Russian destinations leave directly; traffic abroad goes
through the exit host over Hysteria2 or, when that route is blocked, the CDN. This file covers WireGuard client
configs, route selection, entrance secrets, monthly usage, allowances and recovery.

The exit's conversion and deployment, Hysteria2 and CDN client links, CDN resources, and upstream credential rotation
are in [the exit README](../censorship-bypass-exit/README.md). OpenWrt client changes also follow that README and the router's own
deployment procedure.

## Deploy the entrance

Commit and merge configuration changes, then run these commands from an up-to-date checkout of the merged commit on
the entrance host:

```sh
read -r -p 'Entrance host name: ' HOST
sudo nixos-rebuild switch --flake ".#${HOST}"
systemctl is-active sing-box container@vpn-cdn
systemctl --failed
```

Both services must be active and no unit may be failed. A route or CDN selector change on the entrance does not
require an exit deployment. Deploy the exit separately when its users, path, certificate or edge lists change.

The host configuration supplies the entrance's tunnel and container addresses, peer-address function, rule-list
pins, probe URL and peer register. It also sets `homelab.vpn.exit.address` and `homelab.vpn.exit.sshHostKey` for the
pinned usage-report connection to the exit.

## Add a WireGuard config

A config is named `<person>-<number>`, using lowercase letters or digits for the person. Its number is unique, from 1
through 4095, and determines its tunnel addresses. The public keys are repository configuration; client private keys
are neither repository configuration nor server secrets.

Prefer generating the key pair on the recipient's device, so its private key never travels:

```sh
nix shell nixpkgs#wireguard-tools
umask 077
wg genkey | tee client-private.key | wg pubkey > client-public.key
```

Only `client-public.key` goes to the admin. In the entrance host's configuration, add one attribute to
`homelab.vpn.peers`:

- the attribute name is the complete config name;
- `number` is the unused number;
- `publicKey` is the base64 contents of `client-public.key`.

Keep the register in its existing person-and-number order. The host's `homelab.vpn.peerAddresses` function derives
the addresses; do not copy an address from another config or calculate one independently.

Give the recipient these fields for the client file:

| Field | Value |
|---|---|
| `[Interface]` `PrivateKey` | The recipient's own private key. |
| `[Interface]` `Address` | Every address returned by `peerAddresses` for the assigned number, retaining its prefix length and separating entries with commas. |
| `[Interface]` `DNS` | The VPN endpoint's own tunnel addresses from `homelab.vpn.listenAddresses`, without prefix lengths. Keep the IPv4 and IPv6 entries when both are configured. |
| `[Interface]` `MTU` | `1280` |
| `[Peer]` `PublicKey` | The public half derived with `wg pubkey` from the entrance's decrypted `wireguard-key` secret. Print only the public half. |
| `[Peer]` `AllowedIPs` | `0.0.0.0/0, ::/0` |
| `[Peer]` `Endpoint` | The entrance's raw public address from the fleet's address register, followed by `:51867`; do not substitute a DNS name. |
| `[Peer]` `PersistentKeepalive` | `25` |

Deploy the entrance before asking the recipient to connect. Test both a Russian destination and a foreign one;
Russian traffic must remain direct.

There is no client-file renderer in the repository. If an admin renders the file instead of the recipient, create it
under `umask 077`, transfer it over a private channel, and delete the admin's rendered file and temporary key copies
afterwards. Never commit it or attach it to a pull request. Do not record who received a config or which devices hold
it.

For a Hysteria2 household config, add its upstream and same-named CDN users and construct its links using the exit
README.

## Revoke or rotate a WireGuard config

To revoke a config, delete its complete attribute from `homelab.vpn.peers` and deploy the entrance. Every copy of
that named config stops working; revocation cannot distinguish devices or holders. Ask the recipient to delete their
copy, but do not create a holder register.

To rotate a config without changing its addresses, exemptions or usage identity:

1. Generate a replacement key pair on the recipient's device.
2. Replace only the existing entry's `publicKey`, retaining its name and number.
3. Deploy the entrance and hand over the replacement client file privately.
4. Delete superseded client copies. The old public key no longer authenticates after the switch.

If the old key must be stopped before its replacement is ready, revoke and deploy first, then add the replacement as
a separate change.

Rotating the entrance's own WireGuard key is different. Generate a replacement with `wg genkey`, store the bare
base64 private key in the entrance's `wireguard-key.age` without a trailing newline, and deploy. Every WireGuard
client must then replace its `[Peer]` `PublicKey` with the new public half; client private keys, addresses and
public-key entries do not change. Because holders and devices are not tracked, coordinate distribution of that one
changed field to every config holder before switching.

Rotate Hysteria2 users, CDN UUIDs, the XHTTP path, upstream obfuscation and the usage-reading SSH key with the exit
README's procedures.

## Switch the foreign route or CDN

The selectors are in the entrance host's configuration:

- `homelab.vpn.route = "hysteria";` is the everyday route. Change this one value to `"cdn"` when Hysteria2 is
  blocked, and back to `"hysteria"` when it works again.
- `homelab.vpn.cdn.provider = "yandex";` selects Yandex Cloud CDN. Change this one value to `"gcore"` for the
  fallback, and back after Yandex's checks pass.

The selected provider's resource name must already be configured: `homelab.vpn.cdn.yandexName` for Yandex or
`homelab.vpn.cdn.gcoreResourceName` for Gcore. Before selecting Yandex, complete its resource, certificate, edge
allowlist, POST and long-lived-stream checks in the exit README. Use Gcore until those checks pass.

Changing either selector does not change client UUIDs, the XHTTP path, Hysteria2 credentials or WireGuard keys, and
does not require configs to be reissued. The module rewrites the entrance's CDN endpoint fields from the selector
when the confined client starts.

Deploy the entrance after editing a selector. When the CDN route is selected or its provider changes, also run the
exit README's real request through the CDN entrance; an active Xray or sing-box process alone is not a route check.

These selectors control the entrance's handling of WireGuard traffic. They do not rewrite OpenWrt podkop links or
other Hysteria2 clients. Switch those clients with the exit README, deploy each affected router from its permitted
host, and leave their UUIDs and XHTTP path unchanged.

## Monthly usage and allowances

On the entrance, print the current month or a selected month with:

```sh
sudo vpn-usage-report
sudo vpn-usage-report YYYY-MM
```

Months are named in UTC. The report ranks complete config names, never name prefixes: one person's circle can contain
many people. Its WireGuard section separates traffic abroad from Russian-direct traffic. Its Hysteria2 section adds
the same-named CDN usage to the Hysteria2 total and prints the CDN route's total as well.

The `Step` column shows the config's allowance step. For the current month this is its applied rate, which the report
can trail by up to five minutes; an exempt config reads `exempt`. Rates apply independently to upload and download.

| Config kind and monthly counted traffic | Full speed | 1.1 Mbit/s | 550 kbit/s | 275 kbit/s | 137 kbit/s |
|---|---|---|---|---|---|
| WireGuard: traffic abroad only | Below 32 GB | 32 GB to below 48 GB | 48 GB to below 56 GB | 56 GB to below 60 GB | 60 GB and above |
| Hysteria2: all traffic, including CDN | Below 128 GB | 128 GB to below 144 GB | 144 GB to below 152 GB | 152 GB to below 156 GB | 156 GB and above |

The increments after the initial allowance are 16 GB, 8 GB and 4 GB. The first reduced rate is YouTube's figure for
480p video; the last is about 140 kbit/s and remains until the count starts again on the first of the month.
Russian-direct WireGuard traffic neither consumes the allowance nor is slowed.

Each fleet admin's first two WireGuard configs are exempt by default. The host adds complete names of other configs
that carry a fleet machine's traffic to `homelab.vpn.exemptPeers`. Read the effective list with:

```sh
nix eval ".#nixosConfigurations.${HOST}.config.homelab.vpn.exemptPeers"
```

The exempt Hysteria2 configs are each fleet admin's first two household configs and the entrance's `proxy` upstream.
Exemption never hides usage from the report.

The first time a non-exempt config is slowed in a month, `vpn-allowance-alert` posts one line to the alerts room,
naming the config's kind, its complete name and the applied step. Later reductions, and another reduction after a
top-up, do not post again for that config until the next month. The check runs every minute, reading local WireGuard
usage and the exit's current Hysteria2 allowance state. The alerts module supplies delivery, duplicate suppression
and retries; the VPN tells no config holder or other person.

### Top up WireGuard configs

On the entrance, add a number of gigabytes to one or more configs, or to every WireGuard config:

```sh
sudo vpn-allowance add CONFIG [CONFIG ...] GB
sudo vpn-allowance add all GB
```

For example, an 8 GB top-up moves a WireGuard config's first reduction from 32 GB to 40 GB, its second from 48 GB to
56 GB, and every later step by the same amount. Top-ups add up, apply at the next collection and can immediately
restore full speed to a config that is back below its shifted step. They are stored per UTC month and expire when
that month ends. The report's `Top-up GB` column shows their total.

Hysteria2 configs are topped up with the same command on the exit, which counts them. The report shows those top-ups
too, for the current month; for a past one it prints a dash or an unknown step.

## Secrets and recovery

Follow the fleet's secrets runbook to create, edit and re-encrypt age files. Secret values never enter Nix
expressions.

| Secret below the entrance's machine secret directory | Required contents |
|---|---|
| `wireguard-key.age` | The bare base64 WireGuard private key generated by `wg genkey`, without a trailing newline. |
| `vpn-upstream.age` | A sing-box JSON fragment containing the `hysteria-out` and `hysteria-stable` outbounds. Both use the dedicated upstream credentials and obfuscation secret recorded in the exit's Hysteria2 files. |
| `vpn-cdn.age` | A sing-box JSON fragment containing exactly one VLESS-over-XHTTP outbound tagged `cdn`. Its fresh UUID and path match the exit's CDN user and path files. |
| `vpn-usage-ssh.age` | The OpenSSH private half of `fleet.vpn.usagePublicKey`, used only for the forced usage read on the exit. Its issuance and rotation are in the exit README. |

Neither VPN state nor usage history is backed up. On the entrance, `/var/lib/vpn-usage` holds the monthly records and
monthly top-ups, while `/var/lib/vpn-route-probe` holds only transient probe-failure counters. The exit's monthly
records and allowance state are not backed up either. A lost month is gone; a lost current-month WireGuard record
also loses the accounting on which its remaining allowance steps were based.

To restore the VPN on a replacement entrance:

1. Follow the installation and secrets runbooks to create the replacement machine identity. Do not restore a VPN
   backup or create a restic repository for it.
2. Seal fresh age files for the four secrets above to the replacement identity. If an admin can still decrypt the old
   files, re-encrypting the same values preserves client configs and upstream credentials. If the underlying values
   are lost or compromised, generate replacements using the table and the exit README, deploy both ends where
   required, and distribute every changed client credential.
3. Deploy the repository configuration and run the deployment checks. Run the CDN probe as well when that route is
   required.
4. Let usage collection start with new monthly files. Do not manufacture historical counters, top-ups or probe
   counters.

The peer register, public keys, route selectors and CDN resource names all come from the repository; no separate VPN
state export is needed.
