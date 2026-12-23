# ADR-0010: versions come from the lock

status: accepted
date: 2026-12-23

## Context

Some kernel modules the machines need are built outside Linux, and a new kernel series can break them. The servers upgrade every night with nobody watching.
Some programs talk to services that turn old clients away, and a release channel's version stays put for half a year.

## Decision

- Packages and kernels are the release channel's, as `flake.lock` pins it. Nothing sets `boot.kernelPackages`, writes a newer
  version by hand or carries a patch to be newer than the channel.
- A package comes from nixpkgs-unstable, a second input, when the channel's version can't do its job: the service it talks to turns
  that version away, or the channel doesn't carry its fixes. Programs that work together come from the same input. The line that
  takes one says which reason holds.
- What comes from elsewhere is an input of its own in `flake.nix`, whose comment says why and what ends it. What any input builds reaches
  the servers through the fleet's binary cache.
- The lock moves nightly, and only to one with which `nix flake check` passes and every host builds.
- A program the lock installs has its own updater off, so that it moves only with the lock.
- A version the lock doesn't move (an action's tag, an image's digest, a package of ours, a database's major version) has a comment
  `pinned:` with the place that lists newer ones, on its line or on the one above.
- A workaround names the upstream change that ends it, or the test that shows it is still needed.

## Consequences

- The channel's default kernel stays in one long-term series.
- An upstream break stops the lock, not a server.
- Pinned versions are gone through by hand: `git grep -n 'pinned:'` is the list.

## Rejected options

- **Everything from the channel.** One source, but a client half a year old is refused by its service.
- **The unstable channel as the base.** Newer packages, but modules change their options and defaults on any night.
- **The newest kernel.** Newer drivers, but the modules from outside Linux follow it late.
- **Newer versions written by hand.** A package rebuilt from a newer source, or patched, brings one newer version, but somebody
  has to carry and drop each; unstable carries newer versions that nixpkgs maintains.
