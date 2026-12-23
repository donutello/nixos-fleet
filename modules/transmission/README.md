# Torrents

Transmission downloads directly into the media service's libraries on each importing host. Partial downloads live
outside the library and move into the selected folder when complete. The importing host sets
`homelab.media.libraryRoot` and the required `homelab.torrents.rpcUsername`.

| Library | Server-side destination |
|---|---|
| Films | The `films` subdirectory of `homelab.media.libraryRoot` |
| Series | The `series` subdirectory of `homelab.media.libraryRoot` |

There is one shared login for the web interface and RPC phone clients, not an account per person. Its username is
the host's `homelab.torrents.rpcUsername` value; its password is kept in that host's `torrent-rpc.age` file beneath
the fleet's `secrets/` directory.

## Connect

From a shell, print the addresses for the fleet being administered:

```sh
read -rp 'Fleet domain: ' domain
printf 'Web: https://torrent.%s/\n' "$domain"
printf 'RPC: https://torrent.%s/transmission/rpc\n' "$domain"
unset domain
```

Open the printed web address in a browser. It redirects to the `/transmission/web/` path on the same service name,
and the browser asks for the shared username and password using HTTP Basic authentication.

For a phone RPC client, use:

| Setting | Value |
|---|---|
| Server URL, if the app accepts one | The printed RPC URL |
| Scheme | HTTPS |
| Host | `torrent.` followed by the fleet domain |
| Port | `443` |
| RPC path | `/transmission/rpc` |
| Authentication | HTTP Basic, with the shared username and password |

Port 9091 is not a remote access port: Transmission's RPC listener is bound to loopback, and nginx provides the
external HTTPS endpoint.

## Add a torrent

In Transmission's bundled web interface:

1. Choose **Open torrent…** (the **+** action).
2. Under **Please select torrent files to add:**, choose a `.torrent` file, or paste a torrent URL or magnet link
   into **Or enter a URL:**.
3. Set **Destination folder:** to the full path of the desired library. The field starts with the films directory;
   replace it with the series directory for a series. Locate both beneath the importing host's configured
   `homelab.media.libraryRoot`.
4. Leave **Start when added** selected unless the torrent should initially remain stopped, then choose **Add**.

The destination is a directory on the importing host, not a folder on the phone or browser's device. A completed
download is already in the corresponding media library; no rename, move or second import is needed.

## Seed and remove

A torrent seeds until it has uploaded twice its size, then stops. Stopping seeding removes neither the torrent nor
its files.

Select a torrent and use the action appropriate to the intended result:

- **Remove from list…**, confirmed with **Remove**, removes only the torrent entry. Its files remain in the library.
  Continuing the transfer later requires adding its torrent file again.
- **Trash data and remove from list…**, confirmed with **Trash**, removes the entry and deletes that torrent's
  downloaded data. This is the operation that removes a download from the library. No separate trash or
  watch-directory default preserves another copy.

Check the selection carefully before using the second action, especially when several torrents are selected.

## Check the phone interface and the Flood fallback

Run this check on a phone that will use the interface, with the browser in its normal phone-width mode rather than
desktop mode. Repeat it after changing the web client and before retiring a Flood fallback.

Use two distinct, disposable test torrents whose data may safely be deleted. Keep one available as a `.torrent`
file and the other as a URL or magnet link. Never use an existing library torrent for the removal checks.

1. Open the web address, authenticate with the shared login, and confirm that the torrent list and its controls are
   usable.
2. Add the first test torrent by file. Enter the full films destination, start it, and confirm its destination and
   progress in the list.
3. Remove that entry with **Remove from list…** and confirm that its payload remains.
4. Add the same test torrent again with the films destination, then use **Trash data and remove from list…**.
   Confirm that only its test payload is removed.
5. Add the second test torrent by URL or magnet link, entering the full series destination. After it creates
   payload, remove it with **Trash data and remove from list…** and confirm that only its test payload is removed.

If all these operations work in Transmission's bundled interface, keep `services.transmission.webHome = null`;
Flood is not needed. If any required operation fails or is unavailable, the fallback stays: set
`services.transmission.webHome = pkgs.flood-for-transmission` and switch.

Then repeat the same phone check in Flood. Its add dialog calls the destination field **Destination**, and its
removal dialog's data-deletion control is **Delete local data**. Changing `webHome` changes only the served web
assets: the URLs, RPC authentication and nginx route remain unchanged. Do not retire Flood on the basis of a
desktop-browser check or an untested phone assumption.

## Rotate or revoke the shared password

There are no per-person accounts or per-device tokens to revoke. Replacing the shared password and restarting
Transmission revokes the old credential for both the web interface and phone clients; give the new password only to
the people who should retain access.

From the fleet repository root, edit the existing secret according to its entry in the fleet's secrets list:

```sh
read -rp 'Torrent host directory under secrets/: ' torrent_host
(
  cd secrets
  agenix -e "${torrent_host}/torrent-rpc.age"
)
unset torrent_host
```

The decrypted file is one JSON object containing an `rpc-password` string. Store the new password there as
plaintext, and do not begin it with `{`, which Transmission reserves for an already-salted value. Do not add
`rpc-username`: the importing host's `homelab.torrents.rpcUsername` setting already supplies it, and a username in
the credentials JSON would override that setting.

After the change reaches the importing host and that host switches, restart the daemon there:

```sh
sudo systemctl restart transmission.service
```

Editing or re-encrypting the secret, switching, and reloading the unit do not apply the new password by themselves.
The restart runs the pre-start merge that regenerates Transmission's `settings.json` from the configuration and the
decrypted secret.

At startup, Transmission salts the password and rewrites the generated settings file with that salted
representation. Leave the plaintext password in the agenix secret; do not edit the generated file or copy its
salted value back into the secret. A later restart regenerates the file from the secret again.

Verify the rotation by opening the web interface and connecting a phone client with the new password, and confirm
that the old password is rejected.

## State and backup

Transmission has no service database. Its generated `settings.json` is reproduced from the Nix configuration and
the RPC secret at service start, so it is not independent state to restore.

The daemon paths below use the default `services.transmission.home`. If a host overrides that option, apply the same
division beneath its configured home directory.

| Path | What it holds | In the nightly backup |
|---|---|---|
| The `films` subdirectory of `homelab.media.libraryRoot` | Completed film payload, including files retained after seeding stops | No |
| The `series` subdirectory of `homelab.media.libraryRoot` | Completed series payload, including files retained after seeding stops | No |
| `/var/lib/transmission/.config/transmission-daemon/resume` | Per-torrent resume state, saved destinations and progress | Yes |
| `/var/lib/transmission/.config/transmission-daemon/torrents` | The torrent files needed to identify or add the transfers again | Yes |
| `/var/lib/transmission/.incomplete` | Partial payload before it moves to the selected library | No |

The two small state directories preserve the torrent list and make it possible to resume or reconstruct transfers.
Completed and partial payload are excluded because they are the bulk media data and can be downloaded again; backing
them up would duplicate the library rather than preserve irreplaceable service state. The trade-off is that
recovering payload is a new download, not a backup restore, and depends on the data still being obtainable.

## Restore the torrent list

Use the dated-snapshot procedure in the [backup README](../restic-backup/README.md). Restore both registered state paths,
`resume` and `torrents`, into staging and then back to their original absolute paths. There is no database dump to
restore. The service unit is `transmission.service`; keep it stopped while replacing the state, preserve the
restored ownership and modes, and ensure the configured `homelab.media.libraryRoot` is mounted before starting it.

A list restore does not restore completed or partial payload. If the payload is absent, each restored torrent
retains its saved destination and progress but is stopped with a local **No data found!** error, and Transmission
refuses to start it while its files are missing. This is expected after a payload loss.

After starting `transmission.service`, open the web interface and check the restored entries and destinations:

1. **If the files already exist under another directory**, choose **Set location…**. In the **Set Torrent Location**
   dialog, enter that directory in **Location:** and choose **Apply**. This makes Transmission search there for the
   files rather than move or delete data.
2. **To check files already at the saved or newly set location**, choose **Verify local data**. Verification checks
   the local pieces and deletes nothing.
3. **To fetch missing or damaged payload again**, run **Verify local data**, then start the torrent. Transmission
   re-downloads the pieces that are absent or fail verification.
4. **If an entry must be recreated**, first use only **Remove from list…**. Add the corresponding file from the
   restored `torrents` directory through **Open torrent…**, set the full films or series destination, and verify its
   local data before starting it.

Do not use **Trash data and remove from list…** during recovery unless deletion of that torrent's library payload is
explicitly intended. Finish by checking that the expected entries are present, their destinations point into the
correct library, and any payload deliberately retained passes verification.
