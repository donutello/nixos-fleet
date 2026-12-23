# ADR-0003: importing a module switches it on

status: accepted
date: 2026-12-23

## Context

NixOS modules are usually imported everywhere and switched on by an `enable` option. Each fleet imports the
base's modules it wants (ADR-0001), so an import is the only switch it needs.

## Decision

- A module has no `enable` option. A host's import list is its feature list.
- A module imports another one only if it can't work without it on the same machine.
- To learn whether a feature is there or how it is set, it reads that feature's options. For a feature of another machine, it reads
  `fleet.nix`. Importing would install the feature.
- A custom option exists only for what nixpkgs has no option for.
- `flake.nix` finds every entry of `hosts/`, `modules/` and `profiles/` by name. In a fleet, the `modules` gate fails on a
  module of the fleet's own that no host imports. In the base, the example fleet imports every module, so the gate
  proves each one evaluates.

## Consequences

- A module is only its configuration, without an option and a condition around it.
- Two modules may import the same third one, because the module system loads a path once.
- An import made for convenience installs a service.
- The base may hold a module no fleet runs.

## Rejected options

- **An `enable` option per module.** One host can switch off what a profile brings, but every module carries the option and a
  condition, and every host evaluates every module.
- **A list of modules in `flake.nix`.** It shows them in one place, but it is a second edit for each, and the folder already says it.
