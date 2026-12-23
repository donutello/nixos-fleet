# The code map

This repo is the base: how things are done. A fleet is a repo of its own that holds what it has, takes this flake as an
input and builds its machines with one call to `lib.mkFleet` ([ADR-0001](docs/decisions/ADR-0001-base-and-fleets.md)).
The levels run from what every machine has to what one machine alone has: `profiles/base.nix` → `profiles/<kind>.nix`
→ `modules/` here, then the fleet's `fleet.nix` → `hosts/<name>/` ([ADR-0002](docs/decisions/ADR-0002-levels.md)).
The decisions are in [docs/](docs/README.md).

| Path | Holds |
|---|---|
| `flake.nix` | the inputs the modules need, `lib.mkFleet`, the template, the checks on the example fleet, the formatter |
| `lib/` | `mkFleet`, the function that builds a fleet |
| `profiles/` | what machines of one kind have |
| `modules/` | one file or directory per feature |
| `overlays/` | every change to the package set |
| `pkgs/` | packages built here, one file each, as `pkgs.homelab.<name>` |
| `checks.nix` | the gates, as a function of the fleet they check |
| `templates/fleet/` | the starter fleet (`nix flake init -t`): an example fleet of two made-up machines |

## How a fleet is built

A fleet's `flake.nix` has two inputs of its own, nixpkgs and this base, whose nixpkgs inputs follow the fleet's, so
the fleet's lock holds one nixpkgs. Its outputs are `mkFleet { inputs; root = ./.; }`: the fleet's inputs and its folder.

- `mkFleet` reads `fleet.nix`, makes every directory in `hosts/` a machine of that name, and returns the fleet's
  `nixosConfigurations`, `checks` and `formatter`. A directory of an OpenWrt router holds its settings, which its
  deploy tool applies, instead of a NixOS machine.
- A fleet's own `modules/` and `pkgs/` are found the same way as the base's; a name in both is an error, never an
  override.
- Every module gets four arguments: `fleet`, the value of `fleet.nix`; `modules`, every module and profile of the base
  and the fleet by name, which a host imports from; `inputs`, the base's inputs and the fleet's (the fleet's nixpkgs
  among them); and `secrets`, the fleet's `secrets/` folder, where a module finds a machine's secret as
  `secrets + "/<host>/<name>.age"` and one several machines share under `shared/`.
- `system.configurationRevision` is the fleet's commit a machine runs.
- A module names no person, machine, address, domain, cache or key. Where it needs one it reads `fleet`, or declares an
  option that the machine's host sets. What the base reads from `fleet` is what the template's `fleet.nix` shows.
- Adding something is one edit: in a fleet, a machine is a directory and a person a `fleet.people` entry; here, an MCP
  server is a `homelab.mcp` entry and a proxied service a `homelab.proxy` entry.

## Gates

`nix flake check` runs them. None logs into a machine or builds a system. Each gate's comment in `checks.nix` says
what it fails on. The base runs them on the template's example fleet; a fleet runs them on its own machines through
`mkFleet`, and there they also fail on any of the fleet's names found in the base.
