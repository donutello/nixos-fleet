# ADR-0031: every file system is bcachefs

status: accepted
date: 2026-12-23

## Context

Every machine needs a file system. A damaged block must be found, not copied into the backups unnoticed. Some machines
have several disks of different sizes and speeds, and some keep data that must survive a dead disk.

## Decision

Every file system is bcachefs.

## Consequences

- One file system to learn, set up and repair, whatever the machine.
- Every block is checksummed, so a damaged one is found when it is read. Where a file system keeps two copies, the bad one
  is repaired from the good one.
- Disks of any size and speed can be one file system, which keeps what is used often on the fast ones, and a disk joins
  or leaves it while it is mounted.

## Rejected options

- **ZFS.** It is mature and checksums everything, but it is also outside the kernel tree, a pool can't move data between
  fast and slow disks, and its cache takes memory the machine needs elsewhere.
- **btrfs.** It is in the kernel tree, but its own documentation still warns against its parity modes, and it can't move
  data between fast and slow disks.
- **ext4 or XFS over mdadm or LVM.** They are the most proven, but they have no checksums, so a damaged block is copied into
  the backups, and caching is a separate layer to set up.
