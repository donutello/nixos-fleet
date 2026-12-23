# Home automation

Each importing host runs an independent Home Assistant instance for its home. Accounts, devices, integrations,
automations, dashboards and history are administered in Home Assistant and remain in its state. The Nix
configuration supplies the service, packaged integrations, declared switches and sensors, proxy and backup; it does
not reproduce UI-managed state.

A host declares its own controls through `homelab.home.commandSwitches`, `homelab.home.unitSwitches`,
`homelab.home.restartUnits`, `homelab.home.snmpSensors` and `homelab.home.printerAlerts`. Device addresses and other
fleet values come from the fleet's records or host configuration, never from this base module.

Use only local integrations. Do not add Google's text-to-speech integration or utility meters for water or
electricity.

## Sign in and manage accounts

Each instance is a public OAuth2 client of the fleet's Kanidm, named `home-assistant-<host>`. Its
`home-assistant-<host>-users` group grants an ordinary Home Assistant account, and its
`home-assistant-<host>-admins` group grants administrator rights. An administrator does not also need to be in the
users group. Create people and assign these groups by hand in Kanidm; Home Assistant has no sign-up.

### On the web

1. Open the instance's HTTPS address and choose **Login with OpenID Connect (SSO)**.
2. Sign in to Kanidm with the person's passkey, or their password and one-time code.
3. On the first sign-in, Home Assistant creates an account under the person's short Kanidm username. If an existing
   local account has exactly that login username, the OIDC credential is linked to it instead, preserving its data
   and rights. Group membership determines its role when the person signs in.

The integration uses PKCE S256 and ES256-signed tokens. It is a public client and has no client secret to issue or
rotate.

### In the phone app

1. Enter the instance's HTTPS address in the app and begin signing in. The app shows a six-digit code; leave it open.
2. In a browser on the phone or another device, open the same Home Assistant address and sign in through Kanidm.
3. On Home Assistant's approval page, enter the six-digit code and approve the login on the other device. The app
   continues automatically.

The app approval pages belong to Home Assistant. Kanidm needs no redirect address beyond the web client's declared
landing and callback addresses.

After either flow, Home Assistant keeps its own session. It neither stores nor refreshes Kanidm access, ID or refresh
tokens, so an ordinary session does not require daily Kanidm sign-ins. Removing a person from the Kanidm groups stops
new sign-ins but does not end sessions Home Assistant has already issued.

If Kanidm is unreachable, Home Assistant still starts and existing sessions keep working. New OIDC sign-ins fail
until Kanidm returns. Discovery and signing-key retrieval happen during sign-in, not during service startup. There is
no household password fallback.

### The owner's local login

The owner account required by Home Assistant remains its only local username-and-password login. Keep its credentials
in the fleet's shared password vault, whose clients retain offline copies. Do not create local password accounts for
other household members.

From the OIDC welcome page, choose **Default login (username & password)**. Alternatively, open the instance's root
address with `?skip_oidc_redirect=true` appended. This is the owner's required local account, not an alternative
sign-in for everyone.

To remove a person's access:

1. Remove them from the instance's users and admins groups in Kanidm.
2. In Home Assistant, revoke their sessions, refresh tokens and long-lived access tokens.
3. Delete their linked Home Assistant user when its data and automations no longer need that identity. Never delete
   the required owner account.
4. Confirm that the former client cannot open a new session and that no integration or automation depends on a token
   belonging to the removed account.

### Home Assistant updates

Test the OIDC welcome and callback pages when an update changes Home Assistant or the integration. If a Home
Assistant update breaks the integration's login page, hold that update back at the previous working fleet lock until
the packaged integration follows. Do not deploy the broken combination or work around it by adding local password
accounts. Check the six-digit phone-app flow as well before rolling the update out.

## Turn off analytics on each instance

Perform this checklist once on each instance, and check it again after restoring that instance:

1. Sign in with an administrator account.
2. Open **Settings > System > Analytics**.
3. Turn off every analytics option shown: basic analytics, usage analytics, statistics, crash reports and the device
   database or snapshots option when present. Each change takes effect immediately.
4. Leave Home Assistant Alerts enabled. It is the alert feed supplied by `default_config`, not an analytics option;
   its periodic fetch is intentional.

The choice is kept in Home Assistant's state and is included in its backup. Nothing in the managed YAML prevents an
operator from adding a cloud integration later through the UI, so integration changes remain an administrative
review point.

## Change and validate configuration

Home Assistant runs as `hass:hass`, with its configuration directory at `/var/lib/hass` by default, under
`home-assistant.service`.

At each service start, the NixOS module replaces the managed `configuration.yaml` link and its managed
custom-component links. It leaves `.storage` and `secrets.yaml` untouched. Do not edit generated files or store
credentials in them. UI-managed state belongs in `/var/lib/hass/.storage`; a non-public SNMP community belongs in
`/var/lib/hass/secrets.yaml`.

Before restarting after a YAML or secrets change, use **Settings > Tools > YAML > Check configuration**. Then restart
and inspect the service:

```sh
systemctl restart home-assistant.service
journalctl -u home-assistant.service -n 100 --no-pager
```

A secrets-file edit is not applied to the running service until that restart.

## Add or remove a device

1. Choose the device's local integration. Do not substitute a vendor cloud integration for an available local one.
2. Open **Devices & services**, start adding the integration, and enter the device's local address and
   authentication. Take addresses from the fleet's machine records rather than copying them into this module.
   Credentials entered in a config flow remain in Home Assistant's backed-up state.
3. Name the device and its entities for the room or machine they control, then create its dashboard cards and
   automations in the UI.
4. Test both the action and its reported state where the device supports state reporting.
5. To remove it, remove the integration or device entry through **Devices & services** and remove its automations.
   Remove an entry from `secrets.yaml` only after no configured sensor still references it, then validate and
   restart.

### A 3D printer through Moonraker

The packaged Moonraker integration is installed on every importing host. Add it through **Devices & services**:

1. Select **Moonraker**.
2. Enter the printer's address from the fleet's machine records. The config flow defaults to port `7125`; change it
   only when the printer's Moonraker installation uses another port. Select TLS when that installation requires it.
3. If Moonraker requires authentication, enter its API key. Alternatively, enter the Moonraker username and password
   and let the integration fetch an API key. Do not disable printer authentication to simplify setup.
4. Optionally give the printer a display name, then confirm that its sensors and controls appear.

Use the integration entry's **Reconfigure** action after an address, credential or connection change. Reconfiguration
updates the existing entry, retaining its entities and their history. Issue, rotate or revoke the API credential in
Moonraker on the printer, then reconfigure the Home Assistant entry and verify that its sensors recover. Do not copy
that credential into the Nix configuration.

The module's assertions fail if nixpkgs marks the packaged integration broken, preventing a lock update from silently
selecting an unusable package. Move to a packaged, maintained successor if one replaces it.

### A network Zigbee coordinator through ZHA

ZHA's dependencies are installed even though the integration is configured entirely through the UI. The coordinator
is reached over the LAN, not through a USB device on the Home Assistant host:

1. Add the ZHA integration through **Devices & services**.
2. Enter the coordinator's serial-port connection as its `socket://` URL, using the address and port in the fleet's
   machine records. ZHA does not request a baud rate for a socket connection.
3. Let ZHA probe the coordinator's radio type. If autodetection fails, select its actual radio or firmware family;
   do not infer one from the server's USB devices.
4. Pair and remove Zigbee devices through ZHA's device controls, and test every household device through its own
   entities.

The Zigbee network data and its key are part of Home Assistant's backed-up state; no additional network-key file is
required outside that backup. After a restore, reconfigure ZHA to the same socket URL if requested. Do not form a new
Zigbee network or re-pair every device merely because the coordinator needs to be reconfigured.

### A laser printer over SNMP

SNMP is configured on the printer itself. Its community is a credential, not a public configuration value.

1. Sign in to the printer's web management as its administrator.
2. In its SNMP management settings, enable the community-based protocol version used by the declared sensor.
3. Generate an independent random community name and configure it as read-only. Replace or disable the `public`
   community; never use `public` as the new value and do not grant write access.
4. Apply the printer's settings.
5. On the Home Assistant host, add the community to `/var/lib/hass/secrets.yaml`. Its key must be exactly the
   identifier referenced by the host's `homelab.home.snmpSensors` entry, whose `community` value has the form
   `!secret identifier`. Its value must be the new community. Keep the file owned by `hass:hass` and readable only
   by that user.
6. Run Home Assistant's configuration check, restart `home-assistant.service`, and confirm that the declared sensor
   reads the printer without authentication errors.

Only the secret identifier enters the generated YAML; the community itself remains outside the Nix store and the
repository. A sensor's OID, address, port and error behaviour are declared by its host.

To rotate the community, generate a replacement, change the printer's read-only community, update the same
`secrets.yaml` entry, validate and restart Home Assistant, and verify the sensor again. Remove or disable the old
community on the printer. Do not write either value into the repository or a shell command that is retained in logs.

An automation may alert only when toner is exhausted; a low-toner informational state is not, by itself, a reason to
post an alert.

## Switches and SSH keys

Home Assistant's command switches run as `hass`. Their credentials authorize only the action shown in the UI.

| Control | Declaration and authority | State |
|---|---|---|
| Guest Wi-Fi | The host's `guest-wifi-key.age`; its router accepts the public half only for guest-network `on`, `off` and `state` | Reads the router's real state |
| Remote devbox restart | A host secret listed in `commandSwitchSecrets`; the devbox host accepts its public half only for that person's restart command | Plain switch; it cannot read the box's state |
| Local devbox restart | A command switch whose exact unit is also listed in `restartUnits`; no cross-host credential | As exposed by its declared switch |
| Local machine or service | A `unitSwitches` entry; polkit authorizes start and stop only for that exact unit | Reads the unit's active state |

Turning guest Wi-Fi on starts the router's own 24-hour timer. The router's physical button uses the same mechanism,
so neither path can leave a forgotten guest network enabled indefinitely. That timer and the physical button belong
to the router configuration, not to Home Assistant.

### Issue or rotate a guest Wi-Fi key

The private key is one passphrase-free OpenSSH ed25519 key. Generate it on an admin workstation, never on a devbox,
and never reuse one home's key in another:

```sh
work=$(mktemp -d)
chmod 700 "$work"
ssh-keygen -q -t ed25519 -N '' -f "$work/id_ed25519"
read -rp 'Home Assistant host directory: ' home
read -rp 'Router address from the fleet records: ' router_address
```

1. Put the new public key, from `$work/id_ed25519.pub`, in that router's
   `homeRouter.guestWifi.homeAssistantKey`. The router profile retains the `restrict` option and the forced command
   `/usr/sbin/guest-wifi`; do not replace them with an unrestricted shell.
2. Deploy the router. Its Dropbear listener remains LAN-only, with key-only `root` login. The forced script accepts
   only `on`, `off` and `state`; `state` prints exactly `on` or `off`.
3. Encrypt the private half from the fleet repository root and deploy the Home Assistant host:

   ```sh
   (
     cd secrets
     agenix -e "${home}/guest-wifi-key.age" < "$work/id_ed25519"
   )
   ```

4. After verifying the router's SSH host key, test the real-state command on the Home Assistant host:

   ```sh
   sudo -u hass ssh -T \
     -i /run/agenix/guest-wifi-key \
     -o IdentitiesOnly=yes \
     "root@${router_address}" state
   ```

   It must print `on` or `off`. The same forced-command interface accepts `on` and `off`; no other command is
   authorized. The host's command switch uses the same key, address and verbs.
5. Check the Home Assistant switch and its automatic-off timer, then remove the temporary key material:

   ```sh
   shred -u "$work/id_ed25519"
   rm -f "$work/id_ed25519.pub"
   rmdir "$work"
   unset home router_address work
   ```

The key is read by each SSH invocation, so replacing it does not require a Home Assistant restart.

To revoke a key without immediately issuing a replacement, remove its public half from
`homeRouter.guestWifi.homeAssistantKey` and deploy the router first. Verify that the old key can no longer connect.
Keep the expected agenix entry and its recipients until a replacement is installed; deleting a secret that the module
still declares fails the secrets check rather than disabling only the switch.

### Issue, rotate or revoke a remote devbox key

Generate the same kind of passphrase-free ed25519 key on an admin workstation. The devbox unit for a person is
`container@devbox-<person>.service`. On the host running that container, replace the authorized public half while
preserving the single-command restriction: it must restart exactly that person's unit and nothing else. It must not
provide a shell, state query, port forwarding or authority over another box. Deploy the target host's authorization
before deploying the new private key to the Home Assistant host.

Encrypt the private half in the Home Assistant host's directory, using the `devbox-restart-` prefix and the person's
qualifier. List its basename, without `.age`, in that host's `homelab.home.commandSwitchSecrets`, deploy the host,
and test the button. Its command switch invokes only the restricted SSH command and has no state command, so it
remains a plain switch. No Home Assistant restart is needed for a key-only change.

For compromise or permanent revocation, remove the old public half from the target host's authorization first and
deploy that host. Replace the private half separately when restoring the button. Do not substitute an admin's fleet
key or another person's direct devbox control.

### Rotate the printer-alert bot token

The Matrix account and token in `shared/alert-bot.age` are administered through the fleet's chat server. Follow
[the alerts README](../matrix-alerts/README.md) to issue, rotate or revoke them.

Deploy a replacement token to every alert sender and run each sender's documented test before revoking the superseded
token. Home Assistant's `hass`-owned copy is decrypted at activation, and the printer-alert helper rereads it whenever
it posts, so Home Assistant does not need a restart. Do not clear `/var/lib/hass/printer-alerts` during token
rotation: its deduplication state is independent of the bot token.

## Printer alerts

Each declared `homelab.home.printerAlerts` entry exposes a raise action named
`shell_command.printer_alert_<name>` and a matching clear action. UI automations use them as follows:

- Raise an alert only for a jammed print, a failed print, a pause caused by a fault, exhausted filament or exhausted
  toner.
- Clear the same alert key after the fault has recovered.
- Keep a successfully finished print in Home Assistant's dashboard and history only; it never posts to the alerts
  room.

The helper deduplicates a fault across retries and repeated automation evaluations. A failed delivery is retried with
the same transaction identity, so a retry does not create a second room message. Its state is
`/var/lib/hass/printer-alerts/state.json`, inside the backed-up configuration directory. Losing that file can repeat
a currently active alert, but it does not lose printer or service data.

## State and backup

The whole Home Assistant configuration directory on each importing host is in that host's nightly backup to its
declared backup peer. There is no registered PostgreSQL database for Home Assistant and no separate database dump to
load.

Restoring the whole directory preserves, from one snapshot:

- accounts, onboarding and the analytics choice in `.storage`;
- integrations, devices, automations and dashboards;
- the Zigbee network data;
- `secrets.yaml`;
- the recorder's `home-assistant_v2.db` and any SQLite `-wal` and `-shm` sidecars belonging to the same snapshot;
- printer-alert deduplication state.

The managed YAML and component links are regenerated by Nix and are not a substitute for the state above.

## Restore an instance

Use [the common restore procedure](../restic-backup/README.md) with `/var/lib/hass` as the state path and
`home-assistant.service` as the unit. Choose a snapshot from before the loss; do not default to the latest snapshot.

1. Stop Home Assistant and restore the **entire** configuration directory, including hidden files and every SQLite
   sidecar from the same snapshot. Do not merge selected newer files into it or restore only `configuration.yaml`.
   Preserve the restored ownership and modes, with the directory and its state owned by `hass:hass`.
2. Do not load a PostgreSQL dump. Inspect the staged data and the restored `.storage`, recorder database and
   `secrets.yaml` before starting the service.
3. Start Home Assistant and inspect its log:

   ```sh
   systemctl start home-assistant.service
   journalctl -u home-assistant.service -n 200 --no-pager
   ```

   A one-time recovery-mode start is expected after this restore. Read the cause shown by Home Assistant and in the
   unit log. Do not respond by deleting `.storage`, discarding the recorder database, repeating onboarding or forming
   a new Zigbee network.
4. Correct the reported cause and restart `home-assistant.service`. Confirm that it returns to normal operation while
   retaining the restored accounts, devices, automations and history.
5. Verify all of the following before considering the restore complete:
   - the owner can use the sole local login, and an ordinary user can sign in through Kanidm;
   - removed users cannot open a new session or reuse a revoked one;
   - dashboards, automations and recorder history are present;
   - analytics remain disabled;
   - ZHA reconnects to its recorded socket URL without re-forming its network;
   - Moonraker and every declared SNMP sensor read their devices;
   - each guest Wi-Fi switch reports its router's actual state, and its on/off actions work;
   - local and remote devbox controls perform only their declared restart actions;
   - every machine switch starts, stops and reads only its declared unit;
   - printer alerts can use the current bot token without resetting their deduplication state.
