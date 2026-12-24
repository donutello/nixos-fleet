# nixos-fleet

The base that fleets of NixOS machines are built on: the modules, profiles, packages and checks, and the function a
fleet's flake calls. [ARCHITECTURE.md](ARCHITECTURE.md) is the code map, [docs/README.md](docs/README.md) says what
goes where.

**A clone must make sense anywhere.** No secrets, nothing that only one person's machine or tools need, and nothing
about any fleet: no person, machine, address, domain, cache or key.

## Commands

```
format:   nix fmt
check:    nix flake check     (on the template's example fleet)
fleet:    nix flake check --override-input nixos-fleet path:<this clone>     (in a fleet's clone, to check a change
          here against that fleet's machines)
hook:     git config core.hooksPath .githooks   (checks what you push, once per clone)
```

`checks.nix` defines the gates.

## Naming

camelCase for Nix identifiers (options, let bindings, function arguments); kebab-case for files, units, paths and
commands; UPPER_SNAKE for environment variables. A name says what the thing does for the fleet, never the product or
vendor that does it today, because that can be swapped while the job stays. Names upstream defines keep upstream's.
Other languages follow their own convention (PEP 8 for Python).

## Before you write anything

Read [docs/README.md](docs/README.md): where each kind of thing goes, how comments are written, and the list of
decisions (ADRs). Every ADR on that list binds the files it touches; ADR-0001 and ADR-0002 bind every file.

Keep this file short: prune before adding.

## Learnings
