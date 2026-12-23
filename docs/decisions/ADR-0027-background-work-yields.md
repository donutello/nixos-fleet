# ADR-0027: background calls to the main model give way

status: accepted
date: 2026-12-23

## Context

The fleet's main model answers people and agents who wait for it. Other calls to it come from work nobody waits on, and
on one model they can take every slot.

## Decision

- A call to the main model from work nobody waits on is sent at the model's lowest priority, and a cap holds how many
  such calls run at once, so a call someone waits on always finds a slot.
- While the model is away or too busy, such work waits or fails.

## Consequences

- People and agents never wait behind background work.
- Background work slows when the model is busy and stops while it is away.
- A new background helper takes its place by the same rule.

## Rejected options

- **Equal priority.** Nothing to set, but a burst of background calls holds every slot while someone waits.
