# Traffic blocking

Each host that imports this module runs the CrowdSec engine for the site whose `fleet.sites` address register
contains that host. The site's OpenWrt router submits authentication logs and enforces the resulting decisions; the
engine host itself runs no firewall bouncer. A router whose site has an engine declares `homeRouter.crowdsec`. A site
without an engine leaves that option unset, which disables both log shipping and bouncer installation.

The engines are independent. They have no CrowdSec account or console enrolment, share no decisions with each other
or with CrowdSec, and do not update rules from the network. Their parsers and scenarios are installed from the
configuration.

## Log, decision and enforcement path

The path from a log line to a dropped packet is:

1. The engine reads its own SSH journal and `/var/log/nginx/access.log`. The router sends its Dropbear logs as syslog
   to the engine's site address. The engine's syslog listener and firewall accept this traffic only for the site's
   router.
2. The local parsers recognise the engine's `sshd` and `sshd-session` messages, the router's Dropbear messages and
   the fleet's nginx log format. The `fleet/ssh-bruteforce` scenario detects repeated SSH authentication failures;
   `fleet/http-probing` detects repeated HTTP error responses from one client.
3. The engine's LAPI listens on the engine's site address, and its firewall accepts LAPI connections only from the
   site's router. The engine does not apply its decisions to its own firewall.
4. The router's `crowdsec-firewall-bouncer` service authenticates to the LAPI with its own API key and pulls decision
   changes every ten seconds. It installs them in its own `crowdsec` and `crowdsec6` nftables tables, with input and
   forward hooks restricted to the WAN interfaces. Both address families are enabled and the action is `drop`. These
   tables are separate from the router's other firewall rules.

A running bouncer whose next LAPI request fails retains the decisions it has already installed and logs the error.
Revoking a key therefore does not itself remove the router's current blocklist. Use the restart procedure below when
credentials or enforcement are removed.

## Engine administration

Run `cscli` as root on the engine host:

```sh
sudo cscli bouncers list
sudo cscli decisions list
```

No configuration flag is needed. The packaged commands find `/etc/crowdsec/config.yaml` and its generated
`config.yaml.local` overlay automatically. The local client registration made by `crowdsec-setup.service` points the
commands at that engine's LAPI.

The setup unit registers the engine's local machine account only when its credentials file is absent or empty. It does
not create router bouncers, refresh the hub or download rules.

## Issue a router bouncer credential

Use one local bouncer name per router. In these commands, `BOUNCER` is that name; export it in the shell before
running them.

1. On the engine host, create the bouncer:

   ```sh
   : "${BOUNCER:?set BOUNCER to this router's local bouncer name}"
   sudo cscli bouncers add "$BOUNCER"
   ```

   The command prints the API key once. CrowdSec cannot retrieve it later. A preselected key can instead be supplied
   with `cscli bouncers add "$BOUNCER" --key KEY`.

2. Store the key in that router's encrypted secret as one raw key, with no variable assignment and no trailing
   newline. Routers have no secret identities of their own: the file opens with the permitted deployment host's
   identity and every admin's fleet key, exactly as declared by the fleet's secrets list. Edit and re-encrypt it with
   the fleet's secrets procedure.

3. Add a `router.secrets` entry whose attribute name is the placeholder name without its `@` delimiters. Set its
   `file` to the encrypted file's path relative to the checkout's secrets directory, and omit `variable` to select the
   whole file.

   Set `homeRouter.crowdsec.apiKey` to the delimited placeholder, such as `@name@` for an entry named `name`. Set
   `apiUrl` to the engine's LAPI URL in the form `http://<engine site address>:<LAPI port>`, without a trailing
   slash. Set `logAddress` to the same engine's site address and `logPort` to its syslog listener port.

   Deployment renders the key as `crowdsec.bouncer.api_key` in `/etc/config/crowdsec`. The deployer rejects missing
   or unused mappings and rejects a whole-file secret containing a newline.

4. Deploy from the permitted host using the [router deployment procedure](../openwrt-deploy/README.md). Deployment does not
   put the decrypted key in the firmware, the Nix store or the checkout.

5. Verify both ends. On the engine host, `sudo cscli bouncers list` must show the bouncer as valid and its **Last API
   pull** must advance. On the router, inspect the log and tables:

   ```sh
   cat /var/log/crowdsec-firewall-bouncer.log
   nft list table ip crowdsec
   nft list table ip6 crowdsec6
   ```

   The bouncer log records downloaded decisions. The IPv4 table contains the `crowdsec-blacklists` set and the IPv6
   table contains `crowdsec6-blacklists`. The input and forward chains show where enforcement occurs.

Do not use the bouncer's configuration-test mode as part of this verification; it is destructive on a running
enforcement point, as described below.

## Rotate or revoke a credential

Rotation can reuse the same bouncer name: deleting a bouncer removes its database row, after which the name can be
added again.

1. On the engine host, replace the registration and save the newly printed key:

   ```sh
   sudo cscli bouncers delete "$BOUNCER"
   sudo cscli bouncers add "$BOUNCER"
   ```

2. Replace the raw key in the router's encrypted secret and deploy the router.
3. Restart only the bouncer on the router:

   ```sh
   /etc/init.d/crowdsec-firewall-bouncer restart
   ```

4. Repeat the engine and router verification above before considering the rotation complete.

Until the restart, the old running bouncer keeps its installed decisions while its revoked key causes pulls to fail.
Stopping the bouncer deletes only its `crowdsec` and `crowdsec6` tables. Starting it recreates empty tables and, with
a valid key, fetches the complete current decision state. It does not flush the router's other firewall rules.

A restart with a missing or wrong key leaves those tables without the old decisions. The service retries the LAPI
rather than restoring the previous blocklist, so an unsuccessful rotation temporarily removes enforcement.

The configuration-test command is not a read-only alternative:

```sh
cs-firewall-bouncer -t -c /var/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml
```

Its initialisation and cleanup path deletes the same two tables, including a live bouncer's installed decisions.
Never run it as a harmless check on a running enforcement point.

To revoke access without yet removing the router configuration, delete the bouncer on the engine host. To retire the
bouncer permanently, also remove the router host's `homeRouter.crowdsec` configuration and its secret mapping, deploy,
and restart the service to clear decisions already installed. Delete the engine registration with:

```sh
sudo cscli bouncers delete "$BOUNCER"
```

To withdraw every active decision without restarting the router, run this on that site's engine:

```sh
sudo cscli decisions delete --all
```

No confirmation flag is required. The router applies the deletions on its next pull. New log activity can create new
decisions afterwards.

## Rules and pinned collections

The active rules are local configuration items, not hub downloads. Their parser and scenario definitions live in
[`default.nix`](default.nix), and the NixOS module generates numbered `*-nixos-generated.yaml` files below
`/etc/crowdsec`. The repository revision therefore pins their complete content. `crowdsec-setup.service` needs no hub
download to register the local machine account.

CrowdSec refuses to start without a hub index at `/var/lib/crowdsec/data/hub/.index.json`, although no item here comes from
the hub. The setup unit writes an empty one where there is none.

With that local index present, validate and inspect the installed items entirely offline:

```sh
sudo crowdsec -t -error
sudo cscli parsers list
sudo cscli scenarios list
sudo cscli collections list
```

Configuration-supplied items appear as enabled local items, with their local paths. `cscli parsers list -a` and the
corresponding scenario and collection listings only widen the local listing; they do not contact the hub. If the index
is absent, these commands fail before inspecting the local items. Do not run a hub update to bypass that failure.

To check one supplied raw log line, set `LOG_LINE` to the line and `LOG_TYPE` to the matching acquisition label, such
as `syslog` or `nginx`:

```sh
: "${LOG_LINE:?set LOG_LINE to the raw log line}"
: "${LOG_TYPE:?set LOG_TYPE to the acquisition's log type}"
sudo cscli explain --log "$LOG_LINE" --type "$LOG_TYPE"
```

This evaluates the installed local parsers and scenarios without contacting the LAPI or CrowdSec's services, subject
to the same local-index requirement.

After changing rule content, reload the engine:

```sh
sudo systemctl reload crowdsec.service
```

The module's reload first runs `crowdsec -t -error` and only then sends SIGHUP. If validation fails, the signal is
withheld and the running engine keeps its old configuration. A configuration switch reloads the engine when its
CrowdSec settings are the only changed reload triggers.

Local rule changes do not require running `cscli hub update`, `cscli hub upgrade` or a hub collection installation.
Those commands introduce a network dependency this module deliberately avoids.

### Add an upstream collection

Adding a complete upstream collection is a configuration change, not an administrative `cscli` command:

1. Pin the collection's complete source snapshot to an immutable revision and hash in the engine configuration. Mark
   the version with `pinned:` and name the upstream page that lists newer revisions or releases. Review the
   collection's dependency list so that every parser, scenario, context, post-overflow, included collection, AppSec
   configuration and AppSec rule it needs is included in the same pin.

2. Extend [`default.nix`](default.nix) to install the collection YAML as a local item below
   `/etc/crowdsec/collections/`, with all referenced items in their corresponding local directories:

   - parsers below `/etc/crowdsec/parsers/<stage>/`;
   - post-overflows below `/etc/crowdsec/postoverflows/<stage>/`;
   - scenarios below `/etc/crowdsec/scenarios/`;
   - contexts below `/etc/crowdsec/contexts/`;
   - AppSec configurations below `/etc/crowdsec/appsec-configs/`;
   - AppSec rules below `/etc/crowdsec/appsec-rules/`; and
   - included collections below `/etc/crowdsec/collections/`.

   A collection's local name comes from its YAML `name:` field. At the current nixpkgs pin there is no
   `services.crowdsec.settings.collections` option, and the module does not create the collections directory
   automatically. Parser and scenario content can use `services.crowdsec.settings.parsers` and
   `services.crowdsec.settings.scenarios`; contexts, post-overflows and AppSec configurations have corresponding
   `contexts`, `postOverflows` and `appsecConfigs` settings. Other files need explicit local placement.

   Put the matching hub index in place of the empty one, so that `cscli` can describe the collection.

3. Do not use `services.crowdsec.hub.collections` as a substitute for the pin. That option invokes the hub's network
   installer, while this module replaces the stock setup with local machine registration only.

4. Check that the collection's expected log types and parsed fields match the engine's acquisitions and parsers.
   Build and switch the engine host, run the offline validation above, and reload `crowdsec.service`.

5. Set `COLLECTION` to the collection's full upstream name and inspect the installed result:

   ```sh
   : "${COLLECTION:?set COLLECTION to the collection's full upstream name}"
   sudo cscli collections list
   sudo cscli collections inspect "$COLLECTION"
   sudo systemctl status crowdsec-setup.service crowdsec.service
   ```

To update the collection, move its revision and hash together with all referenced item content and the matching local
index, then repeat the same validation and reload. Keep the old Git revision available for rollback. No update should
depend on the engine reaching CrowdSec's hub during activation or startup.

## Configuration, state and recovery

The engine's configuration and runtime paths are:

| Path | What it holds |
|---|---|
| `/etc/crowdsec` | The generated configuration root, including local rule items. |
| `/etc/crowdsec/acquis.d/0-nixos-generated.yaml` | The generated acquisition configuration. |
| `/etc/crowdsec/config.yaml` and `/etc/crowdsec/config.yaml.local` | The packaged configuration and generated local overlay. |
| `/etc/crowdsec/notifications` and `/etc/crowdsec/plugins` | Notification configuration and plugin material. |
| `/etc/crowdsec/profiles.yaml` | The generated decision profiles. |
| `/etc/crowdsec/simulation.yaml` | The generated simulation configuration. |
| `/var/lib/crowdsec/data/console.yaml` | Local console configuration data, even though console enrolment is unused. |
| `/var/lib/crowdsec/data/crowdsec.db` | The engine's SQLite database, including bouncer registrations and decisions. |
| `/var/lib/crowdsec/data/hub` | Local hub items and metadata, including `.index.json`. |
| `/var/lib/crowdsec/data/local_api_credentials.yaml` | The local machine account used by root-run `cscli` commands. |

The engine logs to the journal:

```sh
sudo journalctl -u crowdsec.service
```

It reads `/var/log/nginx/access.log` and the SSH journal as sources; it does not own those logs. The router's bouncer
log is `/var/log/crowdsec-firewall-bouncer.log` on the router.

None of the engine's runtime state is in the nightly backup. In particular, decisions are neither shared between sites
nor backed up, and the router's downloaded blocklists are runtime state too. Local rules and required hub metadata
must be reproducible from the pinned configuration rather than recovered from a backup.

After an engine or server loss, deploy the declared configuration and let `crowdsec-setup.service` create a fresh local
machine registration. The rules return from the repository; old decisions do not. Re-add each router's bouncer, put
the new key through the router secret mapping, deploy and restart the bouncer as above. Until then, a still-running
router can retain its old blocklist but cannot refresh it.

The restored engine starts with no decisions, and new decisions accumulate from subsequent SSH, Dropbear and nginx
log activity. There is no old decision history to restore and no reason to copy another site's database onto it.
