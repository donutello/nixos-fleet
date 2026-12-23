# ADR-0032: a disk is encrypted where its site isn't ours

status: accepted
date: 2026-12-23

## Context

A disk can be stolen or lost with its machine. Encryption makes a lost disk unreadable, but it costs disk speed and
processor time on every read and write.

## Decision

- A machine that travels, or stands at a site we don't control, has its disks encrypted and boots with Secure Boot.
- A machine at a site we control isn't encrypted: there, encryption would spend speed and processor time on a theft the
  site already guards against.

## Consequences

- A lost laptop's data is unreadable.
- A machine at our own site reads and writes at its disks' full speed.
- A disk stolen from our own site is readable, the secrets on it included: the key that opens them is on the same disk.

## Rejected options

- **Encrypt every machine.** One rule everywhere, but the machines at our own sites would pay in speed and processor time
  for protection their site already gives.
