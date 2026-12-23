# ADR-0002: a line lives at the widest level where it is true

status: accepted
date: 2026-12-23

## Context

The levels are split between the base and a fleet (ADR-0001). Machines of a few kinds share most of their configuration. A line in the wrong place is either repeated on every machine that needs
it, or forced on one that doesn't.

## Decision

| Level | Holds |
|---|---|
| `profiles/base.nix` (base) | what every machine has |
| `profiles/<kind>.nix` (base) | what every machine of that kind has |
| `modules/<name>` (base) | a feature that some machines have |
| `fleet.nix` (fleet) | values that several machines read |
| `hosts/<name>/` (fleet) | what is this machine's own, and its imports |

- Where machines of a kind differ, each host imports its side. No host undoes what a profile set.
- A module is one feature, and a kind is one way of using a machine. That two machines share a line makes neither: both write it.

## Consequences

- What a host has is the sum of its imports, with nothing taken away.
- A change to every machine of a kind is one edit.
- A choice most machines make the same way is still written in each host.

## Rejected options

- **A default in the profile, overridden by the exceptions.** The common choice is written once, but a host's imports no longer say
  what it has.
- **Each host lists everything it wants.** It all stands in one place, but machines of one kind repeat the list, and one is forgotten
  when it changes.
- **One profile with a switch per feature.** Fewer files, but every host then states what it doesn't have.
