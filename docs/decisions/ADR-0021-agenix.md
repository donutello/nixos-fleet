# ADR-0021: secrets are agenix files

status: accepted
date: 2026-12-23

## Context

Copies of the repository lie on every admin's machine and on the forge, and the Nix store is readable by every user of a
machine. The machines' and people's public keys are in `fleet.nix`.

## Decision

- Every secret is an `.age` file in `secrets/`, encrypted to the hosts that use it and to every admin, or to its owner alone.
  `secrets/secrets.nix` is the only list of who opens what.
- A module reads `config.age.secrets.<name>.path`. A secret's value never enters an expression.
- Nothing is switched on by a secret's file being there.
- Each machine opens its secrets with a key of its own, made before its disk is formatted, never with its SSH host key.
  Its public half is in `fleet.nix`.
- A machine that travels without an encrypted disk holds only secrets that can be revoked on their own (ADR-0032).

## Consequences

- `secrets.nix` is Nix, so it takes its recipients from `fleet.nix`, and the `secrets` gate compares it with the files without
  decrypting.
- A missing secret fails the gate and doesn't switch a service off.
- A configuration file with a secret inside is put together by the module that needs it, and a changed secret doesn't restart its
  service by itself.

## Rejected options

- **sops-nix.** It has templates and restarts services on a change, but sops reads recipients from a static `.sops.yaml`, which
  would repeat the keys of `fleet.nix`.
- **The SSH host key as the machine's key.** One key less, but replacing a host key would mean encrypting every secret
  again, and the key that answers every SSH visitor would also open the secrets.
