# ADR-0009: a switch never cuts running work

status: accepted
date: 2026-12-23

## Context

The servers switch to a new configuration unattended (ADR-0007). A switch restarts every unit whose configuration
changed, and some units carry work that a restart ends: a person's desktop, an agent's session, a hosted site.

## Decision

- A unit whose restart would end work a person or an agent is doing isn't restarted by a switch. It takes its new
  configuration at its next start: when its person restarts it, or when the machine boots.
- Its README says so, and says how to restart it.

## Consequences

- No one's work dies at the nightly update.
- Such a unit may run an older configuration until it restarts, and a fix to it waits for that restart.

## Rejected options

- **Restarting every changed unit at the switch.** Each unit runs its newest configuration at once, but every night's
  update ends the sessions running then.
