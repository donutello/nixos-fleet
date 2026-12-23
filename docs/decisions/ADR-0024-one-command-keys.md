# ADR-0024: one machine acts on another only through a fixed command

status: accepted
date: 2026-12-23

## Context

Some machines need others to do one thing for them. A general login on the target would let whoever takes the caller
do anything there, and a command built from what the caller sends can be made to run another.

## Decision

- A machine makes another act through an SSH key that the target accepts for one fixed command, or a fixed set of verbs,
  and nothing else: no shell, no forwarding, no sudo.
- The target forces the command for that key, whatever the caller sends. Where a key has several verbs, the target
  compares the caller's whole request with a fixed list, runs the match without a shell and with no arguments, and
  refuses anything else.
- The target names those commands in its own configuration. The caller holds only the key.
- A key serves one caller and one purpose, and is removed alone.

## Consequences

- A caller taken over can do only what its key allows.
- A new action is a new key or verb, written on the target.
- A caller sees only what its command prints.
- Nothing the caller sends becomes part of a command, so there is nothing to inject.

## Rejected options

- **An HTTP API with a token.** Richer, but one more service listening on the target, with its own login to keep.
- **A login with sudo rules.** One account serves many tasks, but it is a shell, and every rule is a door to check.
