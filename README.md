# nixos-fleet

A base for fleets of NixOS machines: modules, profiles, packages, checks and the function that builds a fleet from its
own repository. [ARCHITECTURE.md](ARCHITECTURE.md) describes how the two repositories fit together.

## Start a fleet

In an empty directory, instantiate the template from the base branch for the NixOS release you will run:

```sh
nix flake init -t github:donutello/nixos-fleet/release-26.11
```

The template is a complete example fleet, connected to no other fleet. It uses `cache.nixos.org` and names no other
fleet's servers, VPN, cache or keys.

Make it yours without copying or editing base files:

- Describe the fleet's shared values in `fleet.nix` and replace the example values and secrets.
- Give each machine a directory under `hosts/`. Its imports are its features: importing a module switches it on.
- Put configuration that is only this fleet's in its own `modules/`, `pkgs/` and `overlays/`. A fleet module or package
  cannot take a base module or package's name.
- Keep the fleet's nixpkgs as the only package source. The base input follows it, as the template's `flake.nix` shows.

Format and check the result:

```sh
nix fmt
nix flake check
```

A fleet that uses another fleet's service, such as a binary cache, names it and its own login in its own `fleet.nix`.

## Follow the base

The base has one branch per NixOS release and no `main`. A fleet follows the branch matching its nixpkgs release:
`release-26.11` with `nixos-26.11`, for example. Ordinary updates move the base input only along that branch.

Before taking an update, read that branch's changelog. It lists changes to settings fleets use, including breaking
changes, and says how to follow each one. Then bump the input in the fleet's repository:

```sh
nix flake update nixos-fleet
```

Run the fleet's checks and build every machine before using the new lock. A base update is an input bump, never a merge
of edited base files. When the next release's channel opens, its base branch is cut and the older branch is frozen;
a fleet that stays behind keeps that frozen branch until it moves.

### The release guard

`mkFleet` refuses to evaluate a fleet whose nixpkgs release differs from the base branch's release. The error names
both releases and says either to follow the base branch matching the fleet's nixpkgs or to move the fleet's nixpkgs to
the base branch's release. A mismatched input therefore stops an update at evaluation, before any machine is touched.

### Move to the next release

Nothing moves a fleet between releases by itself. Once the base's port to the new release is done and the fleet is
ready to move:

1. Read the new base branch's changelog, starting with its first entry, which explains how to follow that release's
   changes.
2. In the fleet's `flake.nix`, change nixpkgs to the new NixOS channel and the base input to that release's
   `release-YY.MM` branch in the same change.
3. Update both inputs:

   ```sh
   nix flake update nixpkgs nixos-fleet
   ```

4. Apply the changelog's instructions to every setting and module import the fleet uses.
5. Run `nix flake check` and build every machine before deploying the change.

## Change the base

A feature that would serve other fleets belongs here, not in a fleet-specific copy. Write it generally: name no fleet's
people, machines, addresses, domains, caches or keys; read shared values from `fleet`, or declare an option for a host
to set. Name the module after the program it configures, or with a phrase that says exactly what it does.

Enable the push hook once per clone, then format and run the checks against the example fleet:

```sh
git config core.hooksPath .githooks
nix fmt
nix flake check
```

The example fleet imports every base module, so these checks evaluate a new module too.

Also check the change against a real fleet. With this repository cloned beside that fleet as `nixos-fleet`, run this
in the fleet's clone:

```sh
nix flake check --override-input nixos-fleet "path:$(realpath ../nixos-fleet)"
```

Build the fleet's machines with the overridden input when the change affects their configuration. Send the base change
as a pull request; a fleet keeps only what it has not offered back to the base.
