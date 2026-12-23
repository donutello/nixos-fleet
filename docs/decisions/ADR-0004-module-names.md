# ADR-0004: a module is named for what it is

status: accepted
date: 2026-12-23

## Context

A fleet turns on a base module by importing it by name (ADR-0003), and a fleet's own module can't take a name the
base uses. Whoever reads a host's import list learns what the machine runs from the names alone.

## Decision

- A module that sets up one program is named after that program.
- A module put together from several programs is named by a phrase that says what it does, specific enough that a
  reader of an import list can't take it for something smaller.
- A part that a fleet could use without the rest may also be a module of its own. A larger module imports it only when
  it needs that part set up the same way, and keeps its own when it needs it done differently.
- A word that names a whole kind of service, rather than one way of providing it, is never a base module's name: it
  stays free for fleets.

## Consequences

- Swapping a module's program renames the module; every fleet's import list changes with it, and the base's changelog
  says how.
- Import lists are longer, and say what runs.
- A fleet that wants only part of a larger module imports that part alone, where it is offered.
- The same part can exist twice, built differently, when the larger module needs it done another way.

## Rejected options

- **Names by purpose, without the program.** They survive a swap, but a reader still opens the module to learn what
  runs, and short purpose words are the very ones fleets need.
- **Short names, with a fleet's own modules under a prefix of their own.** It frees the names for fleets, but a
  generic name still tells a reader less than the module does.
