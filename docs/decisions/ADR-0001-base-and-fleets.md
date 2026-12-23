# ADR-0001: a general base, and each fleet in its own repo on it

status: accepted
date: 2026-12-23

## Context

The configuration is useful beyond one fleet: other people build their own fleets with the same modules and rules. Each fleet
has its own people, machines, addresses and secrets, which no other fleet may see or depend on. A fleet must be able to leave out
or change what it doesn't want, and take the base's later improvements without merging them by hand.

## Decision

- Two kinds of repository: **the base**, which holds how things are done (the modules, the profiles, the packages, the checks,
  the function that builds a fleet's machines, the docs on writing a fleet, and a template with an example fleet), and **a
  fleet**, which holds what one fleet has (`fleet.nix`, `hosts/`, its secrets, its fact pages and the records of its own
  choices).
- The base is public. A fleet's repo is private, on a forge of its own, since it shows what runs where and how to reach it.
  Nothing relies on that: its secrets are encrypted there too.
- A fleet takes the base as a flake input and builds its machines with one call to the base's function. It never copies or
  edits a base file.
- The base reads a fleet only through the `fleet` value it is handed. A base file names no person, machine, address, domain,
  cache or key, and a check fails on one.
- A fleet built from the template is connected to no other fleet. One that uses another fleet's service names it in its own
  `fleet.nix`.
- Base modules use the nixpkgs the fleet builds with. A fleet's lock holds one nixpkgs.
- A change that would serve other fleets is made in the base, as a change there.
- The base holds every module its maintainers' fleet runs or plans to run, written generally, but for one that comes with its
  own program (ADR-0005). A fleet imports what it
  wants; the rest is never evaluated for it. No module is kept out of the base on a guess about what other fleets need.
- A fleet's own `modules/` holds what it hasn't offered to the base.

## Consequences

- A base update reaches a fleet as an input bump, and no fleet file it never changed can conflict with it.
- A fleet leaves a base feature out by not importing it (ADR-0003), and changes one through its settings.
- The base is tested on its example fleet, and each fleet on its own machines: two sets of checks, two locks.
- A setting a fleet uses can't change silently: the base lists such changes, with how to follow them.
- A fleet's machines need a key to read their own configuration.
- While a fleet's forge is down, its machines run on but get no updates, and an urgent change goes in from a clone.
- Whoever takes over a fleet's forge controls its machines.
- Debugging across the two needs the base checked out beside the fleet as a local input.
- The base holds modules no other fleet uses. One a fleet doesn't import costs it nothing.
- A feature only another fleet needs lives in that fleet until it is offered to the base.

## Rejected options

- **One repository for everything, with the general part kept clean by a check.** One lock and one set of checks, but another
  fleet can only copy it, and from then on every improvement crosses by hand.
- **A fork of the base per fleet.** It starts in one step, but a fleet changes base files to fit itself, and every later base
  change then has to be merged into each fork by hand.
- **A public repo for each fleet.** Others learn from a real one, and machines fetch it without a key, but it hands an attacker
  the list of what to try and where.
- **A private repo on a hosted forge.** It stays up when the fleet doesn't and is harder to break into, but its owner can read
  everything the repo was closed to hide, and protecting the main branch of a private repo costs a subscription.
- **An existing fleet framework.** It brings deployment, secrets and an inventory ready-made, but replaces the fleet's own with
  its formats and tool, and the ones that stay out of the way are a thin layer over this same shape.
- **Splitting modules into general and fleet-specific by judgement.** It keeps the base small, but every module is a
  guess, made again with each new one.
- **Only modules some fleet runs.** It keeps unused code out, but which base modules a fleet imports is known only inside
  that fleet's repo, so nothing can check it.
