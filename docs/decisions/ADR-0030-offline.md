# ADR-0030: no service needs the outside to run

status: accepted
date: 2026-12-23

## Context

Foreign networks can become unreachable without warning where the machines stand.

## Decision

- A service starts and does its work without any foreign host. What only a foreign host can give (federation, outside mail, weather,
  updates) fails quickly and alone.
- What a person starts may use the outside while it is there, such as a foreign model.
- A dependency is local, or else domestic, or else foreign, in that order.
- Telemetry is off.
- A download that brings something of value from outside, such as firmware, security fixes or spam rules, stays. It fails alone while
  the outside is gone, and comes from a local or domestic mirror where one exists.
- The fleet's binary cache keeps every host's last good system, the flake's inputs and what building them takes, so a changed
  configuration still builds while the outside is gone. A package no host has built waits for the outside.
- A large download, such as an image or a model's weights, is pinned, fetched once onto the disk of the machine that uses it, and
  kept there. It never enters the Nix store, so the binary cache holds none.
- Every copy the fleet keeps, of packages or of data, is on the fleet's own disks.

## Consequences

- A machine can be rebuilt from what the fleet holds. Updates wait until the outside is back.
- An outage shows as an error in one place, because a request that fails at once holds no worker.
- Every new service has to be checked for what it calls.

## Rejected options

- **A copy of everything upstream offers.** Packages the fleet doesn't use yet could still be installed, but the copy is as old as the
  last day the outside was there, and far larger than the servers' disks.
- **A service that relies on a foreign host and has a local one for outages.** The foreign one may be better, but the job is set up
  twice, and one that is rarely used is easily broken when it is needed.
- **Every foreign download off.** Nothing reaches outside unasked, but firmware and rule updates stop, and machines fall behind on
  fixes.
- **Only what is installed.** Nothing extra to store, but no configuration can change during an outage.
- **Large downloads fetched at each start, by tag.** Nothing to keep, but what runs isn't pinned, and it is gone with the outside.
- **Large downloads in the binary cache.** Everything would come from one place, but a second copy of every model and image is
  more than the servers' disks hold.
- **Rented storage for a fuller copy.** More would survive an outage, but every copy would need a subscription.
