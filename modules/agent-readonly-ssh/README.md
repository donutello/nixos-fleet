# Read-only agent SSH

The `server` profile imports this module, which gives each person whose `fleet.people` entry contains `agentsKey` a `<person>-agents` login on
that host. The login can inspect the host and submit registered approval requests; it is not an administrator account.
A person without `agentsKey` gets no login.

`agentsKey` is the public half of a key pair dedicated to this access. Its private half belongs only on that person's
devboxes. It is separate from the person's administrative `fleetKey`, which must never be copied onto a devbox.

In the commands below, `PERSON`, `SERVER`, `SERVER_ADDRESS`, `FLEET_FLAKE` and `PRIVATE_KEY_FILE` denote values for
the fleet, person and server concerned.

## Issue a key and login

1. In a private shell, generate a new SSH key pair dedicated to this person's agent access:

   ```sh
   ssh-keygen -f PRIVATE_KEY_FILE
   ```

   Do not reuse an administrative key, another person's key or a key with broader server access. Keep the private
   file readable only by its owner. Retain it only on that person's devboxes, and never put either private or public
   key material into an agenix secret: the public key belongs in the fleet configuration.

2. Put the complete contents of `PRIVATE_KEY_FILE.pub` into `fleet.people.<person>.agentsKey`. Only the public half
   enters `fleet.nix` or either repository.

3. Install the private key manually on each of that person's devboxes that needs server access and configure the SSH
   client there to present it as `<person>-agents`. The configuration does not provision this private key. As
   `~/.ssh/agents_ed25519` it serves the agents' own [tool for looking at servers](../mcp-look-at-servers/README.md). Do not
   copy it onto a server or another person's devbox.

4. Merge the public-key change through the fleet's normal review process. The ordinary configuration rollout can
   activate it. When access is needed immediately, switch each importing server explicitly instead:

   ```sh
   sudo nixos-rebuild switch --flake 'FLEET_FLAKE#SERVER'
   ```

5. From a devbox holding the private key, verify the login and its fixed command shell:

   ```sh
   ssh -i PRIVATE_KEY_FILE -o IdentitiesOnly=yes PERSON-agents@SERVER_ADDRESS help
   ```

Anyone who gains control of a devbox must be assumed able to use its agent private key. A passphrase or file
permissions do not replace revocation after such a compromise.

## Rotate a key

Use rotation for a planned replacement. There is one published agent key per person, so changing it is a cutover
rather than an overlapping two-key enrolment.

1. Generate a replacement pair and install its private half on the person's devboxes.
2. Replace the value of `fleet.people.<person>.agentsKey` with the replacement public key.
3. Merge the change and switch every importing server. Until a server switches, it still accepts the old key.
4. Verify the new key with the `help` command above on every affected server.
5. Remove the superseded private key and any client configuration that selects it from the devboxes.

If the old key may have been disclosed, use immediate revocation instead of waiting for this orderly cutover.

## Revoke access immediately

Revocation is a configuration change followed by a server switch; deleting the private file from a devbox alone does
not revoke anything.

1. Remove `agentsKey` from that person's `fleet.people` entry. If replacement access is required immediately, put a
   newly generated public key there instead. Do not remove `fleetKey`: that is the person's separate administrative
   key.
2. Merge the change and switch **every** server where the login is authorised:

   ```sh
   sudo nixos-rebuild switch --flake 'FLEET_FLAKE#SERVER'
   ```

   Repeat this for each affected server and do not wait for its nightly switch.
3. Remove the private key from the devboxes and verify that a new connection with the revoked key fails.
4. During a compromise response, also inspect and stop any already running processes belonging to
   `<person>-agents`. Changing authorised keys controls subsequent authentication; it is not, by itself, evidence
   that an existing command or approval-request wait has ended.

Issue a fresh pair before restoring access. Never re-enrol a key that may have been exposed.

## What the login still exposes

The fixed shell offers recent system or per-unit journal entries, loaded units and their states, individual unit
status, listening network sockets, and a collected snapshot of display-device, compute-card and disk-health state.
Where approval integration is configured for the person, it can also submit a registered command and wait for its
result.

It has no sudo, administrative key, secret recipient status, free shell, file upload, TTY, forwarding or tunnel. A
submitted command executes only after the responsible person approves it from their own Matrix account; the agent
session cannot approve itself. Rejection or no answer executes nothing.

**Read-only does not mean harmless.** A stolen key or controlled devbox can still reveal operational information:

- journal entries and unit status can contain user and service names, addresses, command arguments, filesystem
  paths, error details and any sensitive value a service has logged;
- unit listings and listening sockets reveal what runs and which endpoints exist;
- hardware output reveals devices, health and failures useful for timing or targeting an attack; and
- approval requests can be used to pressure or mislead the approver, who must check the requested host, verb and
  arguments rather than approving from the requester's description alone.

This visibility is the remaining blast radius until the key is revoked. The login does not need a backup compromise
or a secret-disclosure bug to become useful to an intruder.

## Changes while Matrix is unavailable

Approval fails closed. While Matrix is unavailable, an agent's requested change remains unapproved and does not run.

An administrator does not wait for Matrix. Log in from your own workstation with your own account and fleet key. SSH
accepts no passwords and no root login. Reach the server directly from its site, through that site's VPN when away,
or through a public administration route where the fleet documents one. Use sudo and the owning service's ordinary
administration procedure; sudo asks for the administrator's own password.

This fallback never justifies copying a fleet key, its passphrase or a sudo password onto a devbox. Local-console,
physical-access and wake-on-LAN steps are machine-specific and belong in that machine's README in the fleet; do not
assume that every server has a remote console.

Matrix bot credentials are separate from agent SSH keys and are managed by the approval module. Revoking one kind of
credential does not revoke the other.

## State, backup and replacement

This module keeps no service data and needs no backup. The users and authorised public keys come from the fleet
configuration. Its hardware snapshot is runtime output under `/run/agent-readonly-ssh/` and is regenerated by the
collector; there is nothing to restore.

Approval requests and their state belong to the approval module, not to this one. A lost devbox-held private key is
not recovered from a server backup: revoke it and issue a replacement. After rebuilding a server, activation
recreates the configured login and collector; no module-specific restore step follows.
