# ADR-0006: a site's router is a host

status: accepted
date: 2026-12-23

## Context

Each site's network has a router, and its settings decide what reaches the machines behind it. Set by hand in the
router's own pages, they can't be reviewed, compared or rebuilt. Small routers have too little flash for NixOS.

## Decision

- A site's router is a host of the fleet: a directory under `hosts/`, read by the same function as the machines.
- A router that can't run NixOS runs OpenWrt. Its firmware is a pinned image from OpenWrt's image builder that holds no
  secret. Its settings, packages and files come from Nix, and nuci pushes them over SSH, checking the router's pinned
  host key; a change that cuts the router off undoes itself.
- A router is rebuilt by flashing the image, starting clean and applying the settings.

## Consequences

- A site's network is reviewed and rebuilt like any machine, and a new site is a new host.
- A clean start proves the settings are complete.
- The gates check each router's generated settings against a sample.

## Rejected options

- **Hand edits in the router's pages.** Nothing to build, but nothing records what was set or why.
- **dewclaw.** Settings from Nix with an undo, but nothing is checked before it goes on, files and users are covered only
  in part, and it has no releases.
- **Liminix.** A router system built by Nix, but it supports few boards, and OpenWrt's packages don't run on it.
- **Settings baked into the image.** Nothing to push, but a change can't be tried and undone without flashing again.
- **A deployer of our own.** Everything as we want it, but about as much code as fixing nuci, all of it ours to keep.
