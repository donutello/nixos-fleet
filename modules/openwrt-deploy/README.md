# OpenWrt routers

A router's host directory in the fleet holds its complete settings. The firmware image contains only the packages, all
that a deployment needs, since a freshly flashed router has no internet yet: no settings, secrets, authorised SSH keys
or fixed Dropbear host key.
A clean flash followed by deployment is therefore both the installation procedure and the test that the declared
settings are complete.

Do not bake credentials into an image or copy an old router's filesystem into a new installation.

## Host configuration and deployment origin

Each router's host configuration supplies:

- its site through `homeRouter.site`; the site's address register supplies the router's final LAN address;
- its board profile through `router.image.profile`;
- its WAN, wireless, VPN-list, entrance, forwarding and optional site-service settings;
- the only permitted deployment host through `router.deploy.from`;
- the router's pinned SSH host key through `router.deploy.hostKey`, which stays unset, and the deployer refuses, until
  the router's first start has made one;
- the deployer private key's runtime path through `router.deploy.identityFile`; and
- the placeholder-to-secret mapping through `router.secrets`, with the corresponding encrypted files listed in
  `homeRouter.secretFiles`.

The deployer checks the machine's hostname and requires a direct, non-gateway route to the router. Reaching the
same address through another network or the VPN is not sufficient. A router that must only be administered from
its own LAN needs that restriction reflected in its deployment origin and the deploying machine's routing.

Board-specific conversion, recovery and serial details belong in the router's host documentation. Values such as
its address, WAN credentials, profile and deployment origin belong in its host configuration, not in this general
procedure.

## Build and deploy

Run these commands from the fleet checkout root on the permitted deployment host. Set `ROUTER` to the router's
directory name under `hosts/`:

```sh
: "${ROUTER:?set ROUTER to the router's host-directory name}"
nix build ".#nixosConfigurations.${ROUTER}.config.router.outputs.image" --out-link router-image
nix build ".#nixosConfigurations.${ROUTER}.config.router.outputs.deploy" --out-link router-deploy
sudo "./router-deploy/bin/router-deploy-${ROUTER}" --check secrets/
sudo "./router-deploy/bin/router-deploy-${ROUTER}" secrets/
```

`--check` decrypts and renders everything without contacting the router. Run it before a flash too: afterwards a refused secret
leaves the home offline.

OpenWrt changes its package lists within a release, so an image that built last week may stop with a hash mismatch. Take the image
builder's newest checksums, `nix flake update openwrt-imagebuilder` in the base, and build again.

Root is required so agenix can use `/etc/ssh/agenix_ed25519` without exposing that identity to an unprivileged
user. Decrypted values are held in a root-only temporary directory under `/run`; they are not written into the
firmware, the Nix store or the checkout.

A successful deployment prints the location of the pre-change archive. Missing, unused, malformed or
undecryptable secret mappings are rejected before the router is changed.

## Firmware artifacts

The image output contains its artifacts directly. Select the artifact whose name contains
`squashfs-sysupgrade` and whose profile matches the router. Factory images, recovery initramfs images and
bootloader files have different purposes:

- the sysupgrade artifact is for an ordinary clean reinstall;
- a factory image and bootloader files are used only where the model's official conversion guide requires them;
- a recovery initramfs boots in RAM and does not, by itself, replace the installed system.

List the candidate sysupgrade and recovery artifacts with:

```sh
find -L router-image -maxdepth 1 -type f -name '*squashfs-sysupgrade*'
find -L router-image -maxdepth 1 -type f -name '*initramfs-recovery*'
```

Do not flash a preloader, FIP or other bootloader component as part of a routine upgrade. An unnecessary
bootloader write can remove the recovery path.

### Clean reinstall from OpenWrt

Build the image, then set `ROUTER_ADDRESS` to the router's current LAN address. Copy exactly one sysupgrade
artifact to the router and run it without preserving settings:

```sh
: "${ROUTER_ADDRESS:?set ROUTER_ADDRESS to the router's current LAN address}"
IMAGE=$(find -L router-image -maxdepth 1 -type f -name '*squashfs-sysupgrade*' -print -quit)
test -n "$IMAGE"
scp -O "$IMAGE" "root@${ROUTER_ADDRESS}:/tmp/"
ssh "root@${ROUTER_ADDRESS}" "sysupgrade -n '/tmp/$(basename "$IMAGE")'"
```

`-O` is there because OpenWrt has no SFTP server. `-n` is essential. It saves no configuration, and the router comes up with an empty overlay: old settings and
packages installed there are gone. The Dropbear host key is regenerated when Dropbear next starts and finds it
missing.

After the reinstall, perform the first-boot bootstrap below and then deploy. Do not restore an old configuration
archive over the clean installation.

A settings-preserving sysupgrade has different semantics: it carries forward the configuration files OpenWrt is
told to keep, including an existing Dropbear host key, but user-installed packages still have to be reinstalled.
That is not the fleet's reinstall procedure.

### Conversion from vendor firmware

Follow the exact model's official OpenWrt installation guide to gain access, select the correct flash layout and
boot its factory initramfs. Where the guide provides a staged conversion to a U-Boot layout, follow that sequence
rather than a direct shortcut. Some vendor-side SSH servers need legacy client options for the initial transfer;
use only the options the model's guide calls for.

Finish the conversion with `sysupgrade -n` and the fleet's built sysupgrade artifact. Then bootstrap SSH and deploy
the complete settings.

## First boot and pinned SSH host keys

A clean OpenWrt installation starts
Dropbear with root's password unset, so empty-password SSH can work on the LAN until a password or key is
installed. A serial console normally gives a root shell without a login. Treat the interval before key
installation as exposed: connect the deployment machine directly, and do not attach the router to an untrusted
network.

Before the first deployment:

1. Connect the deployment machine directly to the new router's LAN. A clean image starts on OpenWrt's documented
   default LAN configuration, with DHCP enabled.
2. Over the temporary local login or serial console, change the LAN interface to the final address declared for
   the router. Reconnect after the address and DHCP lease change, and update `ROUTER_ADDRESS` if it is still set
   to the previous address.
3. Install the public half of the key named by `router.deploy.identityFile` in
   `/etc/dropbear/authorized_keys`. The private key must already exist at that absolute runtime path on the
   permitted deployment host; it must not be a Nix store path.
4. Read the newly generated host key on the router:

   ```sh
   dropbearkey -y -f /etc/dropbear/dropbear_ed25519_host_key | grep '^ssh-ed25519 '
   ```

5. Put the command's single output line in `router.deploy.hostKey` in that router's host configuration.
6. Rebuild the deploy output so it carries the new pin, then run the deployer.

The deployer turns that line into a one-entry known-hosts file and uses strict host-key checking. Do not bypass a
mismatch. After an unexpected change, establish the key through the serial console or another trusted local path
before replacing the pin.

The private host key remains at `/etc/dropbear/dropbear_ed25519_host_key`. A settings-preserving sysupgrade keeps
it. A clean flash, factory reset or full recovery reflash removes it, and the next Dropbear start generates a new
one. Merely booting an initramfs recovery image does not alter the key stored in flash.

After deployment, SSH accepts keys only and answers on the LAN. The web interface is LAN-only and redirects to
HTTPS.

## Secrets, WAN and pinned packages

Create, edit and re-encrypt values by the fleet's `secrets/README.md`; do not repeat decrypted values in a host
configuration. Routers have no agenix identities of their own. Their files open with the deployment host's
identity and every admin's fleet key, as declared by the fleet's secrets list.

`router.secrets` maps every placeholder in the rendered configuration to a relative `.age` file. A mapping with
no `variable` uses the whole decrypted file, which must contain one line. A mapping
with `variable` selects an `UPPER_SNAKE=value` assignment from a multi-value file. `homeRouter.secretFiles` lists
the corresponding checkout files.

The host configuration uses these mechanisms for, as applicable:

- PPPoE username and password assignments;
- the admin entrance's WireGuard private key;
- upstream VPN authentication and obfuscation values;
- the crypt-format web-interface password hash;
- the guest Wi-Fi passphrase; and
- the optional CrowdSec bouncer key.

A DHCP or PPPoE WAN, its device and IPv6 behaviour, and any access-concentrator, service-name, MTU or MRU override
are site-specific host settings. PPPoE requires both credential references. Changing a credential requires a
deployment; editing it only through the web interface would be overwritten by the next deployment.

The pinned VPN-list snapshots and local package files are inputs to the host configuration. Their contents and
checksums travel with deployment, so a cold start does not depend on GitHub or a runtime list-download job.
Changing an installed package version requires a newly built image and a clean flash rather than an in-place
package replacement.

## Deployment safety and archives

Every deployment archives the router's current `/etc/config` before starting the transaction. By default the
archive directory is `/var/lib/router-deploy/` followed by the router's name on the deployment host;
`router.deploy.archiveDirectory` can change it.

The directory is root-only, each archive is mode `0600`, and filenames carry the UTC acquisition time. Archives
are sensitive: the configuration can contain WAN, Wi-Fi and tunnel credentials. Do not commit them or copy them
into an unencrypted location.

The router also receives a temporary rollback snapshot covering its configuration, managed files and package
state. If deployment cannot be confirmed within the watchdog interval, the router restores that snapshot and
reboots. Wait for that rollback before attempting another connection.

The deployment also writes every declared file and `/etc/dropbear/authorized_keys`: the admins' keys, Home Assistant's
restricted one where it is set, and always the deploying machine's own. `/etc/router-deploy-sections` lists the
settings it declared, so that the next deployment removes those that are gone from the config and leaves OpenWrt's own.
A file that is no longer declared stays on the router until its next clean flash.

A deployment that would upgrade, downgrade or replace an existing package is refused because the configuration
archive alone cannot undo that replacement. Use a clean flash instead. Removed declared sections are deleted from
the router, and managed files absent from the old system are removed again during rollback.

The local archives are diagnostic and pre-change recovery material, not complete router images. They are not
automatically pruned, copied off the deployment host or included in the nightly backup.

## Admin WireGuard entrance

The entrance interface is `homeEntrance`. Its addresses, listen port, private-key reference and phone peers are
declared in the router's host configuration.

To add a phone, generate a key pair for that phone, preferably on the phone itself. Add only its public key and
assigned allowed addresses to `homeRouter.wireguardEntrance.peers`, then deploy. To revoke a phone, remove its
peer and deploy. Do not share one peer key between phones.

To rotate the router's entrance key, generate the replacement on a trusted admin machine. At the pinned nixpkgs,
`wireguard-tools` provides both required commands:

```sh
umask 077
nix shell nixpkgs#wireguard-tools
printf '%s' "$(wg genkey)" > entrance.key
wg pubkey < entrance.key > entrance.pub
```

Then:

1. Replace the entrance private-key secret with the contents of `entrance.key`.
2. Deploy the router.
3. Put the contents of `entrance.pub` in every phone's server-peer configuration before relying on the entrance
   again.
4. Remove both temporary plaintext files.

`ssh "root@${ROUTER_ADDRESS}" wg show homeEntrance` shows each phone's last handshake. Be careful with
`uci show network.homeEntrance` and `wg showconf`: deployment resolves the private key into the live UCI configuration, so they
print it. Never copy the private key into a phone configuration, terminal log or unencrypted note.

## Home Assistant's restricted key

Where Home Assistant switches guest Wi-Fi, use a separate Ed25519 key rather than an admin key. Generate a
replacement on a trusted machine:

```sh
ssh-keygen -t ed25519 -N '' -f guest-wifi-key
```

Put the private half in the secret consumed by that Home Assistant host's module. Put the public half in the
router's `homeRouter.guestWifi.homeAssistantKey`, then deploy both sides as their modules require. The private
key's agenix path and runtime ownership are Home Assistant host settings, not router settings.

On the router, the key is authorised only as:

```text
restrict,command="/usr/sbin/guest-wifi"
```

The restriction disables PTY allocation and port, agent and X11 forwarding. Dropbear always runs the forced
script and supplies Home Assistant's requested command through `SSH_ORIGINAL_COMMAND`. The script accepts only
`on`, `off` and `state`; `state` prints exactly `on` or `off`.

To test it, set `HA_KEY` to the private key's runtime path and `ROUTER_ADDRESS` to the router's LAN address. Run
as a user permitted to read that key:

```sh
: "${HA_KEY:?set HA_KEY to the restricted private key's runtime path}"
: "${ROUTER_ADDRESS:?set ROUTER_ADDRESS to the router's LAN address}"
ssh -T -i "$HA_KEY" -o IdentitiesOnly=yes "root@${ROUTER_ADDRESS}" state
ssh -T -i "$HA_KEY" -o IdentitiesOnly=yes "root@${ROUTER_ADDRESS}" on
ssh -T -i "$HA_KEY" -o IdentitiesOnly=yes "root@${ROUTER_ADDRESS}" off
```

To revoke a compromised key, replace the public key on the router and deploy. Rotate the corresponding private
key in Home Assistant's secret at the same time. Possession of this key permits guest-network switching and
nothing else.

## Guest Wi-Fi operation

The guest network has internet access but no forwarding into the LAN. Its committed state is disabled, so it is
off after every restart.

- Releasing the spare button configured as `BTN_9` turns it on. This is not the reset button.
- Home Assistant's `on` and the button start the same router-local 24-hour timer.
- Home Assistant's `off` disables the network and cancels that timer.
- Switching it on again restarts the interval.
- The timer and enabled state are deliberately not committed to flash. A reboot returns to the disabled state
  rather than resurrecting a forgotten guest network.

If Home Assistant is unavailable, use the button to grant temporary access. To inspect or close the network
immediately, an admin can use an authorised fleet key on the LAN:

```sh
ssh "root@${ROUTER_ADDRESS}" /usr/sbin/guest-wifi state
ssh "root@${ROUTER_ADDRESS}" /usr/sbin/guest-wifi off
```

`off` is idempotent. A later `on` starts a fresh timer.

## Other router operations

Where `homeRouter.wakeOnLan` declares a host, an admin can send its wake packet from the router:

```sh
ssh "root@${ROUTER_ADDRESS}" /usr/sbin/wake-lan-host
```

The target's MAC address is in the router's host configuration, and the target's network card must separately be
configured to listen for wake packets.

Where `homeRouter.crowdsec` is set, the router runs only the firewall bouncer and sends its logs to the declared
private control address. The site's server runs the engine and owns the rule collections; see that server's module
documentation for collection maintenance. A site without an engine leaves the router option unset.

## Recovery and serial access

Use the model's official recovery guide and the router's host documentation. For a supported U-Boot layout, a
failed normal boot falls back to the internal recovery image; if that also fails, U-Boot enters a TFTP boot loop.
Holding the reset button while applying power forces the same recovery path.

### TFTP recovery without UART

1. Build or retain the router's secret-free image output.
2. Connect the recovery computer directly and give it the static network configuration prescribed by the model's
   recovery guide.
3. Locate the `initramfs-recovery` artifact in `router-image`. Put it in the TFTP server's root under the exact
   unversioned filename that U-Boot requests; do not substitute the sysupgrade artifact.
4. Hold reset while powering on the router. U-Boot downloads and runs the recovery image in RAM.
5. From the recovered system, install the fleet's sysupgrade artifact with `sysupgrade -n` as above.
6. Bootstrap the regenerated SSH host key and authorised deployer key, then deploy the complete settings.

A RAM-only recovery boot does not change the firmware or host key stored in flash. Writing a new image from the
recovery environment does.

### Serial console

Use only the voltage, pinout and baud rate documented for the exact board. Do not infer them from another model
or from a similar connector. Cross adapter receive to router transmit and adapter transmit to router receive,
connect ground, and leave the board's VCC contact disconnected. An adapter at the wrong logic voltage can damage
the board.

`nix shell nixpkgs#picocom` provides a console client. Use the official device and recovery guides for
bootloader-specific commands and for repairing a damaged bootloader.

## Backup and restore

There is no router service-data set for the nightly backup to protect. The reproducible settings and public keys
are in the repository, and the credentials remain encrypted there. DHCP leases, the guest timer and other runtime
state can be recreated.

The pre-change archives do not change that classification. They contain only a plaintext snapshot of
`/etc/config`: they omit the firmware, package closure, files outside that directory and Dropbear's private host
key, and exist only on the deployment host. Treating them as an off-site or nightly backup would both miss
required material and unnecessarily replicate credentials.

Restore a lost router by building the pinned image, clean-flashing it, bootstrapping SSH, deploying from the
permitted host and updating admin phones if the entrance key changed. An old archive may be inspected for
diagnosis, but it is not the restore mechanism.
