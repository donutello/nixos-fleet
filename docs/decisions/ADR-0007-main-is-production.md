# ADR-0007: main is production

status: accepted
date: 2026-12-23

## Context

The servers upgrade themselves every night. What they install runs as root. Whoever can propose a change can
change the workflows with it, and agents propose changes too.

## Decision

- The servers install the fleet's `main` every night, each with a key that can only read.
- Nobody pushes to `main`. A change is approved and then merged. The one exception is the nightly lock job, which may push
  `flake.lock` after every host has built.
- A run on `main` is never cancelled. A pull request's older run is.
- A hook checks what is pushed on the machine that pushes it. The forge checks it again.
- What builds for the machines is a service of the machine's own that reads only `main`, never a runner of the forge. Pull
  requests are checked where they reach no key of the fleet's.

## Consequences

- One approval guards every server, and `main` is what they run.
- A bad commit is reverted on `main`. No server is pinned.
- The lock job pushes with a credential of its own that branch protection lets past.

## Rejected options

- **Each server runs only a commit approved for it.** `main` can move on while a server waits, but every change is approved twice,
  and something has to keep which commit each server may run.
- **Switching by hand.** Nothing changes unattended, but a machine nobody switches gets no security fixes.
- **The forge's own runner builds `main` too.** One place shows every run, but a pull request can change the workflow and
  so choose that runner, beside the key that writes to `main`.
