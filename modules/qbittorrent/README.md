# Torrents

qBittorrent downloads straight into the media service's libraries, and qui is its web interface at
`torrent.<fleet domain>`. People sign in to qui through Kanidm (group `torrent-users`); qui has no password login, and
qBittorrent has none at all: it listens on loopback, where the firewall lets only qBittorrent itself, qui and root reach
it.

| Category | Folder under `homelab.media.libraryRoot` |
|---|---|
| `films` (also the default, without a category) | `films` |
| `series` | `series` |

An unfinished file ends in `.!qB`, so the media service shows it only when it is complete. Sharing stops at a ratio of 2. No port is forwarded to the peer port (6881).

## Let a person in

```sh
kanidm group add-members torrent-users "$person" --name idm_admin
```

## Phone and other apps

An app can't sign in through Kanidm, so it gets a key of its own: in qui, **Settings → Client Proxy**, create a key for
the app. qui shows an address of the form `https://torrent.<fleet domain>/proxy/<key>`; give the app that address as a
qBittorrent server, with any user name and password. Delete the key to cut the app off.

## Secrets

| File | Holds | Read by |
|---|---|---|
| `shared/kanidm-torrent.age` | the Kanidm client's secret, `openssl rand -hex 32` | the sign-in host and this one |
| `<host>/torrent-session.age` | qui's session secret, `openssl rand -hex 32`; it also encrypts what qui stores, so don't change it | this host |

## State

| Path | Contents | Backed up |
|---|---|---|
| `/var/lib/qui` | qui's database: the server entry, app keys, settings | yes |
| `/var/lib/qBittorrent/qBittorrent/data/BT_backup` | the torrents and their progress | yes |
| the rest of `/var/lib/qBittorrent` | written again from the configuration | no |

`qui-register` adds the qBittorrent entry before qui's first start and leaves `/var/lib/qui/.registered` behind.
qBittorrent's settings are written again at every start, so a change made in an app doesn't survive a restart. The
categories are the exception: their file is only written when it is missing.