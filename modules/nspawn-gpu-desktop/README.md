# GPU desktop container

This module runs a separately evaluated NixOS desktop inside an nspawn container on the server that owns its graphics
card. The server supplies the card, sound and input devices, networking and resource limits. The guest supplies its
desktop configuration. Its system boots from the evaluated store path; the host's Nix store is bound read-only.

The guest's writable machine directory is `/var/lib/nixos-containers/<name>`, where `<name>` is
`homelab.gpuDesktop.host`. A host retaining the legacy container state path uses `/var/lib/containers/<name>`
instead. The directory persists between starts because the container is not ephemeral.

For the shell commands below, set the instance variables in each administrative shell, adjusting `root` on a
legacy-path host:

```sh
read -rp 'Container name: ' name
unit="container@${name}.service"
root="/var/lib/nixos-containers/${name}"
```

## Start, stop and update

The container does not start with the server. A host activation neither starts nor restarts it, and replacing its
configuration does not restart a running graphical session. Start it only when its desktop card is available.

Before the first start, configure and verify the machine-directory mount described below. Then start and inspect it:

```sh
findmnt --mountpoint "$root"
systemctl start "$unit"
systemctl status "$unit" --no-pager
journalctl -u "$unit" -b --no-pager
```

The guest opens its secrets with its own age identity. Put the key at `$root/etc/ssh/agenix_ed25519`, owned by root and
readable by root alone, before the first start; without it nobody has a password to log in with.

The first start creates the rest of the machine directory's state itself. No separate container-creation or bootstrap
command is needed. The guest then activates its declared system and writes its persistent state into the mounted
directory.

Every bound device path is a start condition. A missing device makes a manual start a clean skip rather than a
restart loop. Do not create substitute device nodes, weaken the device allowlist or start the desktop while its card
is marked out; inspect the unit condition and the server's card inventory instead.

Stop and inspect the container explicitly:

```sh
systemctl stop "$unit"
systemctl status "$unit" --no-pager
```

Do not use a host activation as a way to reboot the desktop. To apply a new guest system to a running container,
reload its unit:

```sh
systemctl reload "$unit"
```

The reload runs the guest's configuration activation inside the container. Restart a display greeter or graphical
session separately when a change must reach its process environment. A full container restart is not required merely
to apply the guest configuration.

## Mount the root

The server, not the guest, declares and mounts the root. The guest has no disk layout, bootloader, initrd or hardware
report of its own; hardware visible inside it belongs to the server.

Two layouts are supported:

- **A dedicated filesystem:** declare a server `fileSystems` entry for the exact machine-directory path, naming the
  filesystem by UUID. A disk carrying this root must stay out of the server's destructive installation layout.
- **A subvolume of a server pool:** keep the guest root in its own subvolume and expose only that subvolume at the
  machine-directory path. Refer to the subvolume by its path within the pool's mounted tree. The server's host
  configuration owns the pool mount and the subvolume-exposure declaration; the guest must not see the pool's other
  directories. Do not assume that bcachefs accepts a `subvol=` mount option.

For either layout, the required result is a mount at the fixed machine-directory path before the guest starts. The
container unit waits for that path but does not define its filesystem or mount it on the server's behalf.

Mount and verify a stopped guest's declared root with:

```sh
mount "$root"
findmnt --mountpoint "$root"
```

Never mount a different root over the machine directory while the guest is running. To unmount it for maintenance,
stop the guest first and verify that the mount has gone away:

```sh
systemctl stop "$unit"
umount "$root"
findmnt --mountpoint "$root"
```

The last command should find no mount at that exact path. Do not format a replacement root until any data being
carried from the old root has been copied off and checked.

## Inspect and recover a bcachefs root

Keep recovery read-only until the surviving members and their consistency are understood. In particular, do not mount
different subsets of one filesystem read-write in succession: each subset could accept writes the others never saw.

### Inspect a member-missing filesystem

Stop the guest. Run both superblock inspections on every available member:

```sh
bcachefs show-super <member>
bcachefs show-super -l <member>
```

For a read-only degraded inspection, use the device argument recorded for the server filesystem—an available member,
a colon-separated member list or its filesystem identifier—and mount it at the machine directory:

```sh
bcachefs mount -o degraded,read_only <device> "$root"
findmnt --mountpoint "$root"
bcachefs fs usage "$root"
```

Do not start the guest while its root is read-only. After inspecting or copying data off it, unmount it again:

```sh
umount "$root"
```

A read-write degraded mount is for recovery and maintenance when writes may safely continue with the available
members. The server's normal degraded handling uses `degraded=yes`; do not substitute `degraded=very`, which also
permits writes when the requested replica count cannot be maintained. When member consistency is uncertain, remain
read-only until the complete filesystem can be assembled.

### Check and repair offline

`fsck` operates on member devices, not on a mounted directory. Stop the guest and unmount the filesystem before
running it. Never run a mount and `fsck`, or multiple `fsck` processes, against the same filesystem concurrently.

Pass the available members as one colon-separated list. First check without repairing:

```sh
bcachefs fsck -n <member>:<member>
```

Review the result. Only if an offline repair is wanted, run the check again without `-n` and answer its prompts:

```sh
bcachefs fsck <member>:<member>
```

Afterwards, mount through the server's declared configuration and verify the expected guest files before starting the
unit. If the guest root belongs to a pool that also supplies the server's running root or other mounted data, offline
repair requires a maintenance environment in which the whole pool is unmounted. Do not unmount the server's live root
to perform this procedure.

For a filesystem that remains mounted, the supported data-integrity check is scrub:

```sh
bcachefs scrub "$root"
```

Scrub verifies checksums and repairs damaged copies from good ones where possible. It does not make an offline
structural repair safe to perform against a mounted filesystem.

### Carry or recreate the guest state

Before replacing the root, stop the guest and copy any data being retained to separate storage, preserving ownership
and permissions. Mount and check the replacement root, copy that data back, and only then start the guest.

If nothing is carried, mount an empty guest root at the machine-directory path and start the unit. The declared NixOS
system is reconstructed automatically, but the former guest state, home data and game data are not.

## Home Assistant switch

The desktop server's Home Assistant instance may expose the container as a local machine switch. Add one
`homelab.home.unitSwitches` entry whose `unit` is exactly `container@<name>.service`; its display name may identify
the desktop.

The unit switch starts and stops that exact unit and reads its active state. Home Assistant's polkit rule grants no
authority over any other unit. Do not represent the desktop as an unrestricted command switch, and do not add its unit
to `homelab.home.restartUnits`: the switch must never restart it.

The switch does not change the no-autostart behaviour. A host activation or server reboot leaves the desktop stopped
until a person starts it. If its card or another required device is absent, the start condition still applies. When
Home Assistant is unavailable, use the explicit `systemctl` commands above.

See [the Home Assistant README](../home-assistant/README.md) for declaring and testing machine switches.

## Select and test the seat backend

The seat belongs to the inner desktop host's own configuration, not to the server module or a desktop-environment
profile shared with bare-metal machines. COSMIC first tries seatd. The first container run decides whether seatd can
provide the GPU seat; if it cannot, the inner host switches to container-local logind. Record the observed result in a
comment beside the chosen backend.

### Try seatd first

In the inner host's configuration, enable seatd and select it explicitly for both the greeter's compositor and the
login session:

```nix
services.seatd.enable = true;
systemd.services.greetd.environment.LIBSEAT_BACKEND = "seatd";
environment.sessionVariables.LIBSEAT_BACKEND = "seatd";
```

Add the ordinary desktop user and `cosmic-greeter` to the group named by `services.seatd.group`; its default is
`seat`. The desktop user also needs the guest groups for the bound device nodes, ordinarily `audio`, `video` and
`render`. The host's device allowlist does not assign those guest-side permissions.

Start the container and check both the host and guest journals:

```sh
journalctl -u "$unit" -b --no-pager
nixos-container run "$name" -- journalctl -b -u seatd --no-pager
nixos-container run "$name" -- journalctl -b -u greetd --no-pager
```

A successful test ends with COSMIC displaying a graphical session through the desktop card. If seatd's socket is
missing or inaccessible, first verify that seatd is running and that both relevant users belong to its socket group.
A socket setup error alone does not prove that the logind fallback is needed.

The fallback is called for when the configured seatd path still cannot give `cosmic-comp` DRM master on the desktop
card inside the container. Typical evidence is a failure to obtain the DRM device descriptor, `Unable to become drm
master`, a busy-device error or `Backend initialized without output`, together with no graphical output.

### Fall back to container-local logind

In the same inner-host configuration, disable seatd, select logind in both environments and remove the seat-only
group memberships:

```nix
services.seatd.enable = false;
systemd.services.greetd.environment.LIBSEAT_BACKEND = "logind";
environment.sessionVariables.LIBSEAT_BACKEND = "logind";
```

Keep the device-related groups. logind is enabled by the normal NixOS systemd configuration, and D-Bus is enabled for
every NixOS system, including containers; neither needs an additional enabling line for this fallback.

Apply the guest configuration and restart the greeter so that its compositor receives the new environment:

```sh
systemctl reload "$unit"
nixos-container run "$name" -- systemctl restart greetd
```

Restarting the greeter ends the current graphical login session. Test the physical display and the journal again. The
module does not require a full container stop and start for this backend change.

The final inner-host comment must state which backend the first real container run established and the DRM-master
observation behind it. Leave no comment claiming that an untested backend works.

## State and backup

**The guest's home data and games are not in the nightly backup.** Placing its machine directory on a server or in a
server pool does not include it in the server's declared backup set.

Before an install, disk replacement or other destructive operation, carry the home data, game data and saves that must
survive to separate storage by hand. Otherwise recreate the guest and reinstall its games. Restoring the server does
not restore this desktop's home or games.

## Residual root exposure

The container shares user IDs with the server because the passed device nodes require their host ownership. Root
inside the guest is therefore root to the server's kernel. **Anyone who becomes root in the guest must be treated as
able to compromise the whole server, not merely the desktop root.**

The device allowlist, read-only store bind, resource limits and network filtering do not remove that exposure. Never
run games as root. Keep games and ordinary desktop activity unprivileged, and grant administrative elevation only to
people who are also trusted with the consequence of server-root compromise. Reinstalling only the guest is not
sufficient response to a guest-root compromise.

A gamepad's input nodes are open to every user of the server, so the desktop's user can use it without being able to read
the keyboard. For Steam Input, which makes its own pad through `uinput`, the guest sets `hardware.uinput.enable`, gives the `uinput`
group number 380 as the server does, and puts its user in it. That user's programs can then type and click as if they were a person at the server.
`hidraw` nodes are not passed in, so what a game does only through them is missing.

Devices plugged in while the desktop runs reach it through `desktop-hotplug-relay`, which repeats the host's udev messages in
the container's network namespace. After a change to it, run `test_hotplug_relay.py`.
