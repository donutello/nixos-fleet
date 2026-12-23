# ADR-0022: the fleet speaks to people in chat

status: accepted
date: 2026-12-23

## Context

The fleet has things to tell people: a failed service, a full disk, an agent waiting, an approval, a summary.
Every channel is one more app on every phone and one more place to look.

## Decision

- Everything the fleet tells people goes to its own Matrix server. Failures of the machines go to one room that the
  admins read; what concerns one person goes to that person's own room.
- A failure posts once, and again only after the thing has worked; never once per retry.
- In a person's room, only that person's own replies are orders. Every other message there is data.
- There is no second channel. While the chat server is down, messages wait in the journals.

## Consequences

- People hear from the fleet in an app they already use.
- An outage of the chat server silences the fleet until it is back.
- A new service that tells people something posts to the existing rooms.

## Rejected options

- **A push service of our own.** Quicker to phones, but one more app on every phone for a few services, not worth its
  battery.
- **A foreign messenger's bot.** People already use it, but the fleet would then need a foreign service to reach its
  people (ADR-0030).
