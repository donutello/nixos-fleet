# Storage

This feature adds degraded-mount handling and monthly bcachefs scrubs. A host's configuration owns its pool members,
mount points and device IDs; the fleet's `docs/hosts.md` records each pool's hardware, placement policy and
missing-disk limits.

Run disk and inspection commands as root. Use fixed `/dev/disk/by-id/...` paths for physical disks and verify each
disk's model and serial before changing a pool.

## Boot and operation with a member missing

Mount points listed in `homelab.storage.degradedFileSystems` receive `degraded=yes`. NixOS carries that option into the
initrd's fstab, so a multi-device root can mount with a member absent; no additional boot service or mount option is
needed. The mount still fails if any data has lost its last readable copy.

A boot-critical pool entry must name the filesystem by UUID, or by a member that remains present. A device list whose
first member is the missing disk can prevent the NixOS unlock unit from starting. Do not add
`bcachefs-wait-devices@.service` to this path: it waits for every member and therefore prevents the intended degraded
boot.

While the pool is degraded, services continue to run and the alert identifies the missing member. Until a replacement
has joined and reconciliation finishes, new writes can have one copy fewer than the configured policy requests. Do not
change to `degraded=very`: that additionally permits writes when the requested replica count cannot be maintained.

Use degraded read-write mounts only for recovery and maintenance on one consistent set of members. Never mount
different subsets of the same filesystem read-write in turn; their writes can create conflicting histories. If the
remaining members or their consistency are uncertain, keep the filesystem read-only until it can be assembled.

A member that merely appears late can be returned to the running filesystem with:

```sh
bcachefs device online <device>
```

The installed udev rule normally does this automatically when a member of an already mounted filesystem appears.

## Before adding a disk

`bcachefs device add` formats the named new device and writes its superblock immediately. It is not a dry run and does
not provide a general confirmation prompt. An existing filesystem signature or a multipath-component signature makes
it refuse the device unless `--force` is given. Treat such a refusal as a stop condition: establish what the disk
contains rather than forcing its reuse.

The installation layout is destructive and separate from online pool maintenance. **Never include a disk carrying
data that must survive installation in the host's disko wipe layout**, even if that disk will later be attached to the
installed system. The [installation procedure](../../README.md#install-an-ordinary-nixos-host) requires matching every
layout device to its intended fixed ID before formatting.

Inspect the pool and, when replacing a member, record its placement role before proceeding:

```sh
bcachefs fs usage <filesystem>
bcachefs show-super <existing-member>
```

A replacement does not inherit the departed member's label or device-scoped targets. Supply the recorded settings at
add time with `device add`'s `-l`/`--label`, `--metadata_target`, `--foreground_target` and `--background_target`
options. Any remaining device-scoped setting can be corrected online with `bcachefs set-fs-option -d`; those changes
are persisted in the superblock. If the old member's intended role cannot be established, stop rather than guessing a
label or target.

Per-directory targets, replica settings and cache exclusions are filesystem attributes, including `promote_target`
policy. They survive membership changes and are not reapplied to surviving folders after `device add` or
`device remove`. `bcachefs set-file-option` changes that separate per-directory policy; it is not a routine replacement
step.

## Add a disk online

After completing the checks above, add the new member to the mounted filesystem:

```sh
bcachefs device add <filesystem> <new-device>
bcachefs fs usage <filesystem>
```

Include the placement options required by the host's policy on the `device add` command. Existing folder attributes
and the other members' superblock settings need no reapplication.

## Replace a healthy disk online

Add the successor first, preserving the old member's placement role. Then evacuate the old member:

```sh
bcachefs device evacuate <old-device>
bcachefs fs usage <filesystem>
```

Repeat `bcachefs fs usage <filesystem>` until the old device no longer reports `evacuating` and holds no data. Only
then remove its membership:

```sh
bcachefs device remove <old-device>
```

Never remove a member while evacuation is still moving data. Addition and replacement both take place while the pool
is mounted; a larger successor needs no offline layout step.

## Replace a dead or absent member

There is nothing to evacuate from a member that is already gone. Keep the pool mounted with its declared degraded
option and identify the stale member by its numeric index. A surviving member's superblock and `bcachefs fs usage`
provide the pool information; a device path is not required for the absent disk.

Remove the stale membership by index, supplying the filesystem path:

```sh
bcachefs device remove <absent-member-index> <filesystem>
```

Run removal without force first. If unavailable data prevents removal, `--force` acknowledges that data could not be
migrated; use it only after establishing what was on the missing member and what redundancy remains.
`--force-metadata` separately acknowledges metadata loss and must not be used merely to make an unclear removal
succeed.

Add the replacement with the old member's established label and targets, then inspect reconciliation:

```sh
bcachefs device add <filesystem> <new-device>
bcachefs reconcile status <filesystem>
bcachefs reconcile wait <filesystem>
bcachefs fs usage <filesystem>
```

The filesystem and per-directory replica settings remain configured; reconcile rebuilds redundancy after the degraded
mount and replacement. Do not recreate those counts by hand as a routine recovery step. Confirm from the final usage
and filesystem settings that the requested data and metadata redundancy has returned.

## Scrubs

`services.bcachefs.autoScrub` runs monthly. Its default filesystem list contains one mount point per declared bcachefs
device, avoiding duplicate scrubs for additional mounts or subvolumes. Its timers are persistent, so a missed schedule
runs after the next boot. The root filesystem's units are `bcachefs-scrub-root.service` and
`bcachefs-scrub-root.timer`; other mount points use systemd-escaped path names.

List the actual timers and start the root scrub manually with:

```sh
systemctl list-timers 'bcachefs-scrub-*'
systemctl start bcachefs-scrub-root.service
journalctl -u bcachefs-scrub-root.service
```

For another pool, start the service name shown by its corresponding timer. A scrub verifies checksums and repairs
errors from a good copy where possible. Also inspect the kernel log: affected file paths are reported there.

```sh
journalctl -k
```

A failed scrub unit is posted through the common failed-service alert. New per-device bcachefs I/O errors are also
observed from `/sys/fs/bcachefs/*/dev-*/io_errors`.

## Storage alerts

`alert-hardware.timer` runs `alert-hardware.service` every minute. Together with the SMART and failed-service alerts,
it covers:

- new bcachefs I/O errors;
- a pool mounted degraded or a declared member missing;
- a declared bcachefs filesystem that is not mounted;
- a configured pool or member above 90% full, cleared when it falls below 85%;
- a disk failure reported by SMART;
- a failed scrub service.

`smartd.service` runs a short test every night and a long test each month. It does not post a message merely because a
test ran.

Inspect or exercise the checks with:

```sh
systemctl start alert-hardware.service
journalctl -u alert-hardware.service
journalctl -u smartd.service
sudo post-alert test
```

The last command tests delivery to the alerts room. If Matrix is unavailable, service-driven alerts remain in their
posting units' journals; there is no second notification channel. The [alerts guide](../matrix-alerts/README.md) owns delivery,
suppression and further troubleshooting.

## Capacity and growth

Treat the 90% alert as the signal to act, not as permission to wait until writes fail. Reduce the media library by hand
when space is short, add a disk online, or replace a member with a larger one using the procedures above. There is no
automatic media cleanup. A member-specific fill alert still matters when the filesystem as a whole has free space; the
machines page records those host-specific placement and spill behaviour.

## Restoring service data

Disk membership work is not a service-data restore. If service files or databases were lost, follow the
[backup restore procedure](../restic-backup/README.md#restore-a-service) together with the service's own README. Choose a
snapshot from before the damage, and never initialise a missing repository as part of recovery.
