# Media

Jellyfin serves films and series through nginx on each importing host. nginx publishes it as the `media` service
under `fleet.domain`, with a 64 MB upload limit; the daemon is `jellyfin.service`, running as
`jellyfin:jellyfin`, and Jellyfin itself listens only on loopback. Source files are played as downloaded, directly
where the browser supports them and otherwise through on-the-fly transcoding.

The importing host sets `homelab.media.libraryRoot` to its bulk-storage directory. The libraries are also the torrent
client's download folders:

| Library | Folder |
|---|---|
| Films | The `films` subdirectory of `homelab.media.libraryRoot` |
| Series | The `series` subdirectory of `homelab.media.libraryRoot` |

Jellyfin reads these folders but never renames, re-encodes or writes beside their files. Removing a torrent together
with its data therefore removes that film or series from the library as well. Removing only Jellyfin's library entry
does not preserve a copy elsewhere.

With `homelab.media.transcodeOnCard = false`, Jellyfin transcodes on the processor into H.264 and does not encode
AV1. To use the shared graphics card, the host enables that setting and sets `homelab.media.cardDevice` to its render
node. Jellyfin then uses Quick Sync with AV1 encoding enabled. A browser whose device profile supports AV1 is offered
AV1; other browsers receive H.264. H.264 needs no separate permission setting and no custom client profiles are
required. Existing AV1 files can still play directly in either mode.

LAN discovery is disabled, and Jellyfin 12.4 has no DLNA component to enable. Automatic plugin-catalogue refreshes
and plugin updates are also disabled: Jellyfin and its plugins move with the configuration. Administrator-requested
metadata and artwork fetching remain available.

## Signing in

The OIDC client is named `jellyfin`, with provider ID `kanidm` and issuer:

```text
https://login.<fleet domain>/oauth2/openid/jellyfin
```

Its callback is `/sso/OIDC/Callback/kanidm` on the media service's HTTPS origin. Register that exact URL in Kanidm;
redirect URLs are matched exactly. The client uses PKCE S256 and ES256-signed tokens. The plugin always sends S256
and always validates token signatures, issuer and lifetime. It validates audience when the token carries the client
ID as an audience.

The confidential client secret is the shared agenix file `secrets/shared/kanidm-jellyfin.age`. Encrypt it to the
sign-in host, the media host and the admins, and list precisely those readers in `secrets/secrets.nix`. This module
installs it as `/run/agenix/kanidm-jellyfin`, readable only by Jellyfin. The plugin's XML contains that path rather
than the secret, and the plugin reads the current file when a person signs in.

Who may sign in is Kanidm's `jellyfin-users` group. Members of `jellyfin-admins` also administer Jellyfin; give an
administrator both groups. These names are matched against the `groups` claim. A person with no matching role is
refused rather than admitted with a fallback role.

### On the web

1. Open the media service's HTTPS address and select **Kanidm**. The ordinary username/password form and Forgot
   Password link are hidden.
2. Sign in at Kanidm with a passkey, or a password and one-time code.
3. At the first sign-in, Jellyfin creates an account named from the short `preferred_username`, never the SPN. An
   existing same-name account is adopted with its data. An administrator account is never adopted through the
   username path: link it explicitly from the plugin's account-linking interface if SSO is wanted for it.
4. Later sign-ins recompute access and administration from the current groups. Removing a group therefore takes
   effect at the person's next sign-in.

Jellyfin issues and keeps its own session. It does not retain, refresh or periodically revalidate Kanidm's tokens, so
an open Jellyfin session does not require Kanidm to remain available. Removing someone at Kanidm stops new sign-ins
but does not itself end an already-open Jellyfin session; remove or disable the person in Jellyfin as well when
access must end immediately. Kanidm back-channel logout can end sessions it can identify.

### On TVs and phones

Quick Connect remains enabled even though the password form is hidden.

1. In the TV or phone app, choose **Quick Connect**. Some clients require selecting Manual Login first. Keep the
   displayed six-digit code on screen.
2. In a browser, open the media service's sign-in page and follow **Sign in a device … (Quick Connect)**, or open
   `/sso/OIDC/QuickConnect/kanidm` on that same origin.
3. Sign in through Kanidm, enter the app's six-digit code and select **Authorize**.
4. Leave the app open while it polls; it signs in when authorization completes.

### The local administrator

The administrator created by Jellyfin's first-start wizard remains the one local administrator. Give it a unique
name that is not any person's Kanidm short name, keep its password in Vaultwarden and do not link it to an OIDC
identity. It can then still sign in while Kanidm is unavailable at:

```text
https://media.<fleet domain>/sso/OIDC/LocalLogin
```

This page is only the required local administrator's access, not a fallback login for other people. Ordinary people
have no Jellyfin password beside Kanidm. Linking an account to SSO switches it away from password sign-in. The plugin
also refuses to demote the last enabled administrator.

### Client-secret rotation and account removal

Rotate the OAuth2 client secret with the sign-in service's procedure, then write the new value into the same shared
agenix file for both hosts. Jellyfin reads the file at sign-in, so no plugin configuration edit is needed. Test a new
web sign-in before discarding the old value anywhere it is still required. Revoke the client at Kanidm to disable all
new OIDC sign-ins; the local administrator remains available for recovery.

To add a person, create their Kanidm account by hand and add them to `jellyfin-users`. Add `jellyfin-admins` only for
a Jellyfin administrator. To remove a person, remove them from both Kanidm groups, then open **Dashboard → Users** in
Jellyfin, open that user's **…** menu, select **Delete** and confirm. Deletion removes the account, its login and its
watched/progress state, but no media file. Do not delete the local administrator as part of removing a Kanidm person.

The OIDC configuration is seeded only when absent because a successful provider test or first login writes discovery
pins into it. Subsequent provider configuration changes belong in the plugin's administration page. If the issuer
changes, use its **Test Connection** operation to establish new pins; clearing the `Pinned*` fields makes the next
login pin the replacement through trust-on-first-use instead.

## Subtitles

The pinned OpenSubtitles plugin is installed from its release archive into Jellyfin's plugin directory at service
start. The archive supplies both `meta.json` and `Jellyfin.Plugin.OpenSubtitles.dll`; nothing is downloaded from
Jellyfin's plugin catalogue at run time. The plugin's provider name in library settings is **Open Subtitles**.

### Login secret

Set `homelab.media.openSubtitlesSecret` on the importing host to the secret's base name, without `.age`. The module
reads it through the fleet's `secrets` argument as:

```text
secrets/<host>/<configured base name>.age
```

The decrypted value is the plugin's complete XML configuration. It contains the OpenSubtitles.com username and
password; the plugin's API key is compiled into the plugin and is not another credential to supply. Its schema is:

```xml
<PluginConfiguration>
  <Username>the account name</Username>
  <Password>the account password</Password>
  <CredentialsInvalid>false</CredentialsInvalid>
</PluginConfiguration>
```

The password is clear text inside this XML, both in the decrypted secret and in Jellyfin's live configuration. The
live file is installed as `jellyfin:jellyfin` with mode `0600`. Jellyfin may rewrite it when an administrator saves
the plugin configuration or when a failed login marks the credentials invalid. The service-start installation
replaces those edits with the agenix value, so the secret is the authoritative copy. Login tokens are kept only in
memory and disappear when the process stops or its configuration changes.

Add the file to the fleet's `secrets/secrets.nix`, encrypted to the media host and the admins. To create it without
printing the password or having to escape XML by hand, run this from the fleet repository root:

```sh
read -rp 'Media host secret directory: ' MEDIA_HOST
read -rp 'Secret base name configured on the host: ' SUBTITLE_SECRET
read -rp 'OpenSubtitles username: ' SUBTITLE_USERNAME
read -r -s -p 'OpenSubtitles password: ' SUBTITLE_PASSWORD
printf '\n'
export SUBTITLE_USERNAME SUBTITLE_PASSWORD
(
  cd secrets
  python3 - <<'PY' | agenix -e "${MEDIA_HOST}/${SUBTITLE_SECRET}.age"
import os
import sys
import xml.etree.ElementTree as ET

root = ET.Element("PluginConfiguration")
for name, value in [
    ("Username", os.environ["SUBTITLE_USERNAME"]),
    ("Password", os.environ["SUBTITLE_PASSWORD"]),
    ("CredentialsInvalid", "false"),
]:
    ET.SubElement(root, name).text = value
ET.ElementTree(root).write(sys.stdout.buffer, encoding="utf-8", xml_declaration=True)
PY
)
unset MEDIA_HOST SUBTITLE_SECRET SUBTITLE_USERNAME SUBTITLE_PASSWORD
```

Deploy the configuration and restart Jellyfin so it reads a new or rotated login:

```sh
systemctl restart jellyfin.service
systemctl is-active jellyfin.service
journalctl -u jellyfin.service -n 100 --no-pager
```

To rotate the login, generate a replacement at OpenSubtitles where appropriate, write the same secret again and
restart the service. To revoke access, disable or change the account at OpenSubtitles and then replace the secret;
there is no persistent plugin token to revoke separately.

### Languages and automatic downloads

Automatic downloading is Jellyfin's core **DownloadSubtitles** scheduled task, with the OpenSubtitles plugin acting
as its subtitle provider. With no trigger file of its own, the task runs at its default 24-hour interval. Do not give
it an empty trigger list: that would disable automatic downloading.

For each of the films and series libraries, open its library settings and apply all of these:

- Select **Russian** and **English** as subtitle download languages. Their serialized language codes are `rus` and
  `eng`; setting no languages disables automatic downloading for that library.
- Enable skipping downloads when embedded subtitles are present. Together with Jellyfin's per-item check, this keeps
  both embedded and sidecar subtitles and leaves a language alone once that language is present.
- Disable skipping solely because an audio track matches the requested language. The deciding condition is whether
  the requested subtitle language is missing, not whether the file has audio in that language.
- Disable saving subtitles with media. Downloaded subtitles then go into Jellyfin's internal metadata state rather
  than beside the video, which also works with this module's read-only library mount.
- Leave **Open Subtitles** enabled among the library's subtitle fetchers.

The underlying per-library values are:

```text
SubtitleDownloadLanguages = [ "rus", "eng" ]
SkipSubtitlesIfEmbeddedSubtitlesPresent = true
SkipSubtitlesIfAudioTrackMatches = false
SaveSubtitlesWithMedia = false
DisabledSubtitleFetchers does not contain "Open Subtitles"
```

After changing either library, the task can be run immediately from **Dashboard → Scheduled Tasks**, or left to its
next daily run. Downloaded subtitles use the video's name with its language and, where supplied by the provider,
`forced` or `sdh` markers.

### Forced subtitles, quota and outside access

The pinned plugin cannot ask OpenSubtitles to return **only** forced, foreign-parts subtitles. Its search filters the
language and media type, with hash or identifying metadata where available; forced status is only read from a search
result. If a returned result is foreign-parts-only, the plugin preserves that flag and Jellyfin records it in the
saved subtitle name. The automatic task takes the first search result, so it does not guarantee a forced-only match.

The numerical daily download limit is not settled here: the account class is unknown, and the pinned plugin states
no fixed per-account-class number. It uses the account information returned by OpenSubtitles, including remaining
downloads and the reset time. Automated searches return no results while the reported remaining allowance is zero;
an interactive download then raises a rate-limit error. Check the actual account's current allowance and reset time
through OpenSubtitles rather than assuming a quota.

For login, language information, account information, search and download negotiation, the plugin contacts only
`https://api.opensubtitles.com/api/v1`. The returned download link supplies the host for the subtitle bytes
themselves. Its login token is cached until the token's expiry. Requests are limited to five per second; HTTP 429
uses the server's retry delay and HTTP 502 uses a short delay, with at most five retries. The plugin sets no shorter
HTTP timeout than the client's default. Losing this outside service can delay or fail metadata and subtitle fetching,
but it does not prevent Jellyfin from starting or playing files already present.

## Create the first administrator

Do this before the router forwards public HTTP and HTTPS to the importing host.

1. From a machine on that host's LAN, or connected through its administrator VPN entrance, temporarily map the media
   service name to the host's fixed address. As root on the client machine:

   ```sh
   read -rp 'Fixed address of the media host: ' media_address
   read -rp 'Fleet domain: ' domain
   cp --remove-destination /etc/static/hosts /etc/hosts && chmod u+w /etc/hosts
   printf '%s %s\n' "$media_address" "media.${domain}" >> /etc/hosts
   printf 'Open https://media.%s\n' "$domain"
   ```

2. Open the printed HTTPS URL. Before the first successful ACME issuance, nginx uses its temporary self-signed
   certificate, so the browser warning is expected for this bootstrap visit. Keep the service name in the URL rather
   than substituting the address.

3. Complete Jellyfin's first-start wizard:

   - **Welcome to Jellyfin!** Choose the server name and preferred display language, then **Next**.
   - **Tell us about yourself** — create the administrator with a unique username that is not any person's Kanidm
     short name and a strong password, confirm the password, then **Next**. Keep this credential in Vaultwarden. Do
     not leave this page unclaimed while enabling public forwarding.
   - **Set up your media libraries** — add the two libraries from the table above, with the appropriate film or series
     content type. Use the importing host's configured `homelab.media.libraryRoot` value to locate their exact
     folders.
   - **Preferred Metadata Language** — choose the metadata language and country/region, then **Next**.
   - **Set up Remote Access** — keep **Allow remote connections to this server** enabled so connections relayed by
     nginx are accepted. This does not open Jellyfin's own port in the firewall.
   - On **You're Done!**, select **Finish**. Because the ordinary password form is hidden, sign in through
     `/sso/OIDC/LocalLogin` on the media service's origin.

4. Apply the subtitle settings in [Languages and automatic downloads](#languages-and-automatic-downloads) to both
   libraries. This selects the two languages, keeps existing subtitles and stores new downloads in Jellyfin's own
   state.

5. Create people's Kanidm accounts and groups as described in [Signing in](#signing-in), then test one ordinary web
   sign-in and one Quick Connect authorization. Check that an administrator receives administration only through
   `jellyfin-admins`.

6. Put the system's own file back with `ln -sfn /etc/static/hosts /etc/hosts`. Only after the administrator can log in may the router's public web-port
   forwarding be enabled. The temporary certificate is replaced by the real ACME certificate after issuance
   succeeds.

## Correct a wrong match

Jellyfin obtains names, descriptions and artwork from its metadata providers and keeps that information in its own
state, not beside the media files. Correct a wrong film or series match in Jellyfin rather than renaming the
downloaded files:

1. Open the item's menu and select **Identify**. If the item's metadata is locked, unlock it first.
2. Enter any known combination of **Name**, **Year**, and the provider ID fields offered for the item, such as
   **IMDb Id**, **TMDb Id** or **TVDb Id**. Fewer criteria can produce more results.
3. Select **Search**, then choose the correct entry under **Search Results**.
4. Enable **Replace existing images** if the old match's artwork must also be replaced. The selected match replaces
   the item's metadata either way.
5. Select **OK** and check the item's details and artwork.

## State and backup

These paths use Jellyfin's default state directory. If a host overrides the upstream state-directory options, apply
the same division beneath its configured directories.

| State | Backup and recovery |
|---|---|
| `/var/lib/jellyfin/data/jellyfin.db` | Accounts and per-user watched/progress state. Immediately before each nightly backup, SQLite's online backup writes a consistent standalone snapshot to `/var/backup/jellyfin/jellyfin.db`; that snapshot is included in the importing host's backup. |
| `/var/lib/jellyfin/config/system.xml` and `/var/lib/jellyfin/config/network.xml` | Server settings, the completed-wizard marker, Quick Connect and network/proxy settings. Included directly in the nightly backup. |
| `/var/lib/jellyfin/config/ScheduledTasks/` | Task schedules, including the disabled automatic plugin-update task. Included directly in the nightly backup. |
| `/var/lib/jellyfin/root/default/` | Library markers and options, including their folders and per-library subtitle settings. Included directly in the nightly backup. |
| `/var/lib/jellyfin/plugins/configurations/Jellyfin.Plugin.OIDC.xml` | Provider configuration and its discovery pins. Included directly in the nightly backup. The client secret itself is not in this file. |
| `/var/lib/jellyfin/plugins/configurations/Jellyfin.Plugin.OIDC.UserProviderMap.json` | The persistent mapping between OIDC identities and Jellyfin accounts, including account links and back-channel logout state. Included directly in the nightly backup. |
| `/var/lib/jellyfin/metadata/` | Fetched descriptions, artwork and downloaded subtitles. Not backed up; fetch them again after the libraries are present. |
| `/var/lib/jellyfin/plugins/SSO-OIDC-Authentication_2.2.0.0/` and `/var/lib/jellyfin/plugins/opensubtitles/` | The pinned plugins' manifests and assemblies. Not backed up; installed again from the configuration at service start. |
| `/var/lib/jellyfin/plugins/configurations/Jellyfin.Plugin.OpenSubtitles.xml` | The live plugin login. Not backed up; installed again from the host's agenix secret at service start. |
| The configured `homelab.media.libraryRoot` tree | The films, series and torrent data. Not backed up; obtain the media again independently of a Jellyfin state restore. |

The staged database snapshot is removed after the nightly job. Restic retains its copy in the snapshot sent to the
receiving host.

## Restore Jellyfin

Use the [common restore procedure](../restic-backup/README.md) to choose a snapshot from before the loss. Stage all of these
paths from that snapshot:

- `/var/backup/jellyfin/jellyfin.db`
- `/var/lib/jellyfin/config/system.xml`
- `/var/lib/jellyfin/config/network.xml`
- `/var/lib/jellyfin/config/ScheduledTasks`
- `/var/lib/jellyfin/root/default`
- `/var/lib/jellyfin/plugins/configurations/Jellyfin.Plugin.OIDC.xml`
- `/var/lib/jellyfin/plugins/configurations/Jellyfin.Plugin.OIDC.UserProviderMap.json`

Jellyfin has no registered PostgreSQL database, so there is no database dump to load. Its unit is
`jellyfin.service`. The pinned plugins and the OpenSubtitles login are reinstalled from the configuration and the
host secrets when the unit starts; do not stage a plugin directory or a live OpenSubtitles configuration file
instead.

With the common procedure's `staging` variable still set, stop Jellyfin and put the database back before restoring
the completed-wizard marker:

```sh
systemctl stop jellyfin.service

install -d -o jellyfin -g jellyfin -m 0700 \
  /var/lib/jellyfin/config \
  /var/lib/jellyfin/data \
  /var/lib/jellyfin/root
install -d -o jellyfin -g jellyfin -m 0750 \
  /var/lib/jellyfin/plugins/configurations

install -o jellyfin -g jellyfin -m 0600 \
  "$staging/var/backup/jellyfin/jellyfin.db" \
  /var/lib/jellyfin/data/jellyfin.db

for file in network.xml system.xml; do
  install -o jellyfin -g jellyfin -m 0640 \
    "$staging/var/lib/jellyfin/config/$file" \
    "/var/lib/jellyfin/config/$file"
done

for file in \
  Jellyfin.Plugin.OIDC.xml \
  Jellyfin.Plugin.OIDC.UserProviderMap.json
do
  install -o jellyfin -g jellyfin -m 0600 \
    "$staging/var/lib/jellyfin/plugins/configurations/$file" \
    "/var/lib/jellyfin/plugins/configurations/$file"
done

rm -rf \
  /var/lib/jellyfin/config/ScheduledTasks \
  /var/lib/jellyfin/root/default

cp -a \
  "$staging/var/lib/jellyfin/config/ScheduledTasks" \
  /var/lib/jellyfin/config/ScheduledTasks
cp -a \
  "$staging/var/lib/jellyfin/root/default" \
  /var/lib/jellyfin/root/default

chown -R jellyfin:jellyfin \
  /var/lib/jellyfin/config/ScheduledTasks \
  /var/lib/jellyfin/root/default

rm -f \
  /var/lib/jellyfin/data/jellyfin.db-wal \
  /var/lib/jellyfin/data/jellyfin.db-shm

sqlite3 /var/lib/jellyfin/data/jellyfin.db 'PRAGMA integrity_check;'
```

The integrity check must print exactly `ok`. Do not start Jellyfin if it reports an error. The standalone snapshot
needs no old WAL or SHM file; leftover sidecars belong to the replaced database and must not be restored with it.

Start Jellyfin and inspect its start-up log:

```sh
systemctl start jellyfin.service
journalctl -u jellyfin.service -b
```

Sign in through Kanidm with a restored ordinary account and check its watched/progress state. If Kanidm is
unavailable, use the restored local administrator at `/sso/OIDC/LocalLogin`. If the restored identity map is present
but every OIDC sign-in is refused, inspect the Jellyfin log before editing that map; malformed JSON makes the plugin
refuse SSO sign-ins without overwriting the file.

If Jellyfin presents the first-start wizard instead, do not create another administrator. Confirm that the restored
database is in place, then stop Jellyfin, mark the wizard complete and start it again:

```sh
systemctl stop jellyfin.service
sed -i '/IsStartupWizardCompleted/s/false/true/' /var/lib/jellyfin/config/system.xml
systemctl start jellyfin.service
```

If either library is absent, recreate it on **Dashboard → Libraries → Libraries**, using the corresponding folder
beneath the host's configured `homelab.media.libraryRoot`. Keep the existing media files unchanged, and reapply that
library's subtitle settings.

Once both libraries exist, fetch their descriptions and artwork again. On each library's context menu, select
**Scan library → Refresh**:

- Choose **Search for missing metadata** and then **Refresh** to fill absent descriptions and artwork.
- For a complete metadata and artwork replacement instead, choose **Replace all metadata**, enable **Replace existing
  images**, and then **Refresh**.

The page's **Scan All Libraries** button only starts a plain scan; use the per-library refresh dialog when metadata
must be fetched again. Metadata and subtitle fetching need their external providers and can be retried when
connectivity returns; neither prevents local playback. Run **DownloadSubtitles** manually after connectivity returns,
or leave it to its daily schedule, to replace subtitles that were not backed up.

After the refresh finishes, verify both libraries and one restored account's watched/progress marker. Then finish the
common restore procedure's cleanup, including removal of any temporary name mapping and staging directory.
