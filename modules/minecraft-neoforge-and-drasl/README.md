# Minecraft and Drasl

Each importing host runs an on-demand Minecraft server named `forge` and a Drasl authentication service. The host
configuration supplies the game and loader pins, mod pins, game port and resource limits. Player accounts and
invitations are administered in Drasl, not in the repository.

Drasl's public base URL is `https://drasl.` followed by `fleet.domain`. Appending `/web/admin` gives its
administration page, and appending `/authlib-injector` gives the authentication URL used by launchers. The address
and port players enter for the game come from the fleet's machine records.

## Start and stop the game

The game does not start at boot. Start and inspect it with:

```sh
systemctl start minecraft-server-forge.service
systemctl status minecraft-server-forge.service
```

Stop it with:

```sh
systemctl stop minecraft-server-forge.service
```

An in-game `stop` is different: the service is configured to restart after the game process exits, so that command
starts the server again. An explicit `systemctl stop` leaves it stopped.

Where the host declares this unit as a Home Assistant unit switch, that switch performs the same start and stop
operations and shows whether the unit is active.

## Use the console

The console exists only while the game is running. As root, attach to its tmux socket with:

```sh
sudo tmux -S /run/minecraft/forge.sock attach
```

An operator in the supplementary `minecraft` group can run the same command without `sudo`. The socket is owned by
`minecraft:minecraft` and is group-writable; other users cannot attach to it.

Press `Ctrl+b`, then `d`, to detach. Detaching leaves the game running. Remember that entering `stop` at this console
restarts the server rather than leaving it stopped.

## Administer Drasl

Only administrators may issue invitations. Registration requires an invitation and creates both a Drasl account and
its first player profile.

### Create the first administrator

When Drasl starts with no users and invitation-only registration, it prints an initial invitation URL to its journal.
Find it with:

```sh
journalctl -u drasl.service
```

Look for the line beginning `No users found! Here's an invite URL:` and open that URL. Complete the registration
using a username listed in the host's `services.drasl.settings.DefaultAdmins`; this module takes that list from
`fleet.admins`.

After registration, sign in on Drasl's front page with that username and password. Administrators can open **Admin**
from the link at the top right, or go directly to the base URL with `/web/admin` appended.

A username in `DefaultAdmins` is a permanent administrator through the web UI: Drasl cannot demote it while that name
remains in the configuration.

### Invite a player

1. Sign in as an administrator and open the **Admin** page.
2. Select **+ New Invite**.
3. Under **Pending Invites**, copy the new registration link. It has the form of Drasl's base URL followed by
   `/web/registration?invite=` and the invitation code.
4. Send that link privately to the intended player.
5. The player opens the link and enters a **Username** and **Password**. The link carries the invitation code; this
   configuration does not offer a UUID field.

That one registration creates the login account and a player of the same name. The player uses that name in game.
The UUID is derived from the player name using Minecraft's offline-name algorithm.

To revoke an unused invitation, find it under **Pending Invites** and select **× Delete** on its row. Deleting an
invitation does not affect an account that has already registered.

### Remove a player or account

First delete any unused invitation intended for that person from **Pending Invites**. Then choose the appropriate
removal:

- **One player profile:** on the **Admin** page, open the account through its username. On the account page, select
  **Delete Player** on that player's row and confirm the irreversible deletion.
- **The entire account:** on the **Admin** page, select **Delete Account** on the user's row and confirm the
  irreversible deletion. This removes the account and all of its player profiles.

Deleting a player or account also deletes its stored launcher sessions and access tokens, so those credentials stop
working without a separate revocation step. A deleted player cannot join this online-mode server until a player
profile exists again.

Deleting a player does not reserve its UUID or retain its uploaded appearance. Skin and cape files are deleted when
no remaining player uses them. If a player is later created with the same name, offline UUID generation gives it the
same UUID again, so world data and permissions keyed by that UUID still match; its uploaded skin and cape do not
return. After deletion of an entire account, its username is available for registration again.

Deleting an account does not remove its username from `fleet.admins`. If such an account is registered again under
the same listed name, it is an administrator again. Change that list through the fleet's normal configuration
process when administrative access must not return. Removing a Drasl player also does not edit the game's operators
list; remove any operator entry separately when required.

## Build and hand out the client pack

The client pack contains exactly the jars marked for clients and for both sides in the host's pin list. Build it from
the fleet repository root:

```sh
read -rp 'Name of the fleet host running Minecraft: ' host
nix build ".#nixosConfigurations.${host}.config.system.build.minecraft-client-mods"
unset host
```

The `result` symlink points to the generated folder of jars. Include this attribute in the fleet's routine cached
build. Once that build and its jar inputs are in the fleet's binary cache, the same pinned pack can be materialized
again from the cache without fetching the mods from their original sites.

Give each player a copy of the folder's contents, not the `result` symlink or Nix store paths. A copy handed to
another computer must dereference the links, for example:

```sh
pack=$(mktemp -d)
cp -aL result/. "$pack/"
```

Hand out `$pack` as a folder or archive through the fleet's usual file-sharing method. Neither the generated pack nor
the server's mod files are backup state; both are rebuilt from the pinned URLs and hashes.

## Set up a player's launcher

Use PolyMC for players whose copies are not licensed; Prism refuses that setup. The player needs their invitation
registration and the client pack before beginning.

1. Create a new instance using the Minecraft version in the importing host's `pins.minecraftVersion`.
2. Open the instance's **Version** page, choose **Install NeoForge**, and select exactly the version in
   `pins.neoForge.version`. Do not substitute a newer game or loader version.
3. Open **Profiles > Manage Accounts** and choose **Add Authlib-Injector**.
4. Enter Drasl's base URL with `/authlib-injector` appended as the authentication URL. Enter the Drasl account
   username—the same name as the player—and either the Drasl password or the **Minecraft Token** shown on the
   account page. The launcher's generic account label does not change this identifier.
5. PolyMC obtains and attaches authlib-injector itself when needed. Do not download a separate Java agent or add a
   manual `-javaagent` argument to the instance.
6. Right-click the instance and select **Folder**. Open its `.minecraft` directory, create `mods` if necessary, and
   copy every jar from the supplied client pack into it.
7. Launch the instance with the Authlib-Injector account selected. Add the game server using the address and port in
   the fleet's records, then join it.

The client and server then use the same pinned loader and shared mods, while logins and skins come from Drasl.

## State and backup

By default, the game directory is `/srv/minecraft/forge`. If the host overrides
`services.minecraft-servers.dataDir`, replace `/srv/minecraft` with that value in the paths below.

The importing host's nightly backup includes exactly these service paths:

| Path | State |
|---|---|
| `/srv/minecraft/forge/world` | The game world |
| `/srv/minecraft/forge/ops.json` | The operators list |
| `/var/lib/drasl` | Drasl's complete state: its account database, signing key, skins, capes and SQLite sidecar files |

Drasl has no registered PostgreSQL database and no separate SQL dump. Its database and sidecars must come from the
same snapshot. When restoring both game and authentication state, use one snapshot for all of it.

The world, operators list and Drasl state are backed up; mod jars and the generated client pack are not. The latter
are reproducible from the host's pins.

## Restore the world or operators list

Use [the common restore procedure](../restic-backup/README.md), selecting a snapshot dated before the loss rather
than `latest`.

1. Stage `/srv/minecraft/forge/world`, and `/srv/minecraft/forge/ops.json` as well when the operators list is being
   restored.
2. Stop `minecraft-server-forge.service`.
3. Inspect the staged data, then replace the destination world rather than merging it with newer files. Restore the
   operators file separately when requested. Preserve the restored ownership and modes, with game state owned by
   `minecraft:minecraft`.
4. Start the service and inspect its log:

   ```sh
   systemctl start minecraft-server-forge.service
   journalctl -u minecraft-server-forge.service -n 100 --no-pager
   ```

5. Attach to the console or join with an authorized player. Verify the expected world state and, when restored, the
   operators list.

Complete the common procedure's staging and temporary-name-resolution cleanup after verification.

## Restore Drasl

Use the same common restore procedure and a snapshot from before the loss. If the world is also being restored,
select the same snapshot for both.

1. Stop the game and Drasl:

   ```sh
   systemctl stop minecraft-server-forge.service drasl.service
   ```

2. Restore the **entire** `/var/lib/drasl` state, including hidden files and every SQLite `-wal` and `-shm` sidecar
   present in the snapshot. Do not restore only `drasl.db`, and do not load a PostgreSQL dump.
3. With the module's dynamic user, `/var/lib/drasl` can be a symlink to `/var/lib/private/drasl`. Restore through the
   configured path without replacing that symlink with an ordinary directory. Drasl's numeric UID and GID are
   allocated dynamically, so do not try to preserve identity by assigning a previously recorded numeric owner.
   systemd reconciles ownership below its state directory when the service starts.
4. Start Drasl and inspect it before starting the game:

   ```sh
   systemctl start drasl.service
   journalctl -u drasl.service -n 100 --no-pager
   systemctl start minecraft-server-forge.service
   ```

5. Verify that an administrator can sign in, existing users and players are present, pending invitations match the
   chosen snapshot, and skins are served. Then have a player authenticate through the launcher and join the restored
   world.
