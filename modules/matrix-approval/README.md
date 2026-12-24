# Approval

This module is a fleet's single approval implementation. It executes only registered commands, on the host where the
service runs, after the responsible person approves the request in their own Matrix notices room. One registered command
takes a whole shell line: `run-as-root-PERSON`, for an admin's agents (see
[the agents' login](../agent-readonly-ssh/README.md#one-line-as-root)).

The devbox, forge and upkeep features register their own verbs here. Their privileged credentials remain with the
owning feature on the server; a channel secret contains only the Matrix bot's credentials.

## Register a verb

The module that owns an action adds an entry to `homelab.approval.commands`. Importing the approval module installs the
service; there is no separate enable option.

A command registration has these parts:

- Its attribute name is `<host>/<verb>`. `<host>` must equal that machine's `homelab.inventoryName`, and the verb
  is kebab-case. A registration cannot name another machine as its host.
- `channel` names an existing entry in `homelab.approval.channels`. The channel's `approver` is the one Matrix user
  whose reaction decides its requests, and `secret` is the agenix secret name described below.
- `description` is the plain-language action shown in the Matrix proposal.
- `arguments` is the ordered list of accepted arguments. Each has a camelCase `name` and a Python regular-expression
  `pattern`; the default pattern, `.+`, requires a nonempty value.
- `argv` is a nonempty argument vector. A declared argument occurs as a complete `{name}` item, exactly once, and there
  are no undeclared placeholders. Substitution never joins an argument with other text or evaluates it as shell syntax.
- `unattended` maps box names to permission to run without asking. Leave it at its default empty set where every action
  must wait for approval. An omitted box is always off.

The local users allowed to submit requests are entries in `homelab.approval.requesters`. The socket authenticates the
operating-system UID, and that identity's channel must match the command's channel. A requester with no `box` can never
receive an unattended allowance. An unattended box name must also belong to a declared requester.

The service checks the argument count, rejects control characters and matches each complete argument against its
pattern. It then executes `argv` directly, without a shell, as root, with `/` as the working directory and standard
input closed. Keep the registered action narrow and its validation correspondingly strict. There is no execution
timeout; an action that can hang must enforce its own bound. Invocations of one named command are serialized, while
different commands may overlap.

Standard output and standard error are captured in the request record. Only the final 64 KiB of each is retained, with
earlier output marked as omitted.

After changing registrations, run:

```sh
nix fmt
nix flake check
```

The configuration assertions reject a command for another host, an unknown channel, mismatched arguments and
placeholders, an unknown requester channel, and an unattended allowance for an undeclared box.

## Submit and decide a request

From an approved requester account, use:

```text
approval-request HOST VERB [ARGUMENT ...]
```

The client prints JSON status records and waits for a final result. Its request ID is eight lowercase hexadecimal
characters. To follow an existing request belonging to the same operating-system user, use:

```text
approval-request --wait REQUEST_ID
```

Only success returns a zero exit status. Rejection, failure, refusal and an unavailable service return nonzero.

The bot posts the description, the arguments as code, the command, the requester and the request ID in the person's
unencrypted notices room, with the reactions ✅ and ❌ under it. A lone argument, such as a shell line, stands there
exactly as it was sent, without quotes around it. To decide it, that person clicks one of them. The first click
counts: taking a reaction back changes nothing. Every other reaction is ignored, and so is every message.

Only the configured approver's own Matrix account can decide the request. A message from an agent, another room member,
or the session requesting approval is data, never a decision. An old room message cannot decide a newly created
request. No answer leaves the request pending and executes nothing; rejection is final. Requests do not expire merely
because they are old, so reject an obsolete pending request explicitly.

## Channel credentials

Each channel's `secret` option names an agenix secret on the host running the approval service. Declare the
corresponding entry in the fleet's `secrets/secrets.nix` as `<using-host>/<secret-name>.age`, encrypted to that host's
identity and every admin's fleet key. No other host and no agent is a recipient. Keep the file armoured.

A channel serving one person's notices and approvals uses that person's dedicated, non-admin Matrix bot and
unencrypted room. Invite only the bot and that person. Do not reuse an alerts bot, another service's agent account, or
another person's approval bot. An alerts bot's shared secret is independent and is not rotated with a person's channel
secret.

The plaintext is an assignment file containing:

- `DEVBOX_NOTIFY_TOKEN`: the bot's access token. `MATRIX_TOKEN` is accepted as a fallback, but the shared notices and
  approval file uses the `DEVBOX_NOTIFY_` assignments.
- `DEVBOX_NOTIFY_ROOM`: the room address the bot joins. `MATRIX_ROOM` is accepted as a fallback.
- `DEVBOX_NOTIFY_HOMESERVER`: the Client-Server API base URL. If this assignment is absent, the module uses
  `fleet.alerts.homeserver`.

The homeserver value is a direct API base URL, not a Matrix server name requiring `.well-known` discovery. Keep tokens
out of Nix expressions, command lines, shell history and the approval state file.

### Provision a bot

Use the [chat procedure](../matrix-synapse/README.md) to create the dedicated non-admin account, manage its devices and issue its
token. Invite it only to the appropriate person's room, then put the issued values into that person's assignment file.

### Create, edit or re-encrypt the secret

Follow the fleet's [secrets guide](../../secrets/README.md), using the agenix input pinned by its checkout. From an
admin workstation's fleet clone:

```sh
cd "$(git rev-parse --show-toplevel)/secrets"
agenix() {
  nix run --inputs-from .. nixos-fleet#agenix -- "$@"
}
read -r -p 'Absolute path to your fleet private key: ' key
read -r -p 'Secret entry (<using-host>/<secret-name>.age): ' file
agenix -i "$key" -e "$file"
agenix -i "$key" -d "$file" >/dev/null
```

Pass the private key directly with `-i`; age reads that file and asks for its passphrase when necessary. It does not
use `ssh-agent`. Without `-i`, its fallback search covers only the standard SSH identity filenames. Editing an existing
token does not require a new `secrets.nix` entry.

If a recipient rule or an admin's fleet key changes, re-encrypt each affected file without changing its plaintext:

```sh
EDITOR=: agenix -i "$key" -e "$file"
```

Then run the fleet's gates from its checkout root:

```sh
cd "$(git rev-parse --show-toplevel)"
nix flake check
```

Commit the encrypted change on a branch and merge it through the normal pull-request process.

An edited `.age` file is not enough by itself. Activation must install its plaintext before the service can read it.
After the change reaches `main`, switch the approval host from its fleet's flake and restart the service:

```sh
sudo nixos-rebuild switch --flake '<fleet-flake-reference>#<approval-host>'
sudo systemctl restart approval.service
```

The switch activates `/run/agenix/<secret-name>`; restarting without that switch would reread the previous value. The
channel reads its secret during channel setup, not on every Matrix request, so the approval restart is required. No
approval-unit or Synapse restart is needed on a separate chat server.

### Rotate a token

Finish or reject pending requests before changing a bot, device or room. Such an identity change resets the channel's
stored sync cursor, and old room messages are deliberately not replayed into new state.

For an orderly rotation:

1. Leave the old credential working and issue its replacement for the same dedicated bot through the chat procedure.
2. Update the appropriate `.age` file, verify it, run the checks and merge the change.
3. Switch the approval host and restart `approval.service` as above.
4. Update every notices consumer that shares the assignment file. A timer-driven `site-sync` consumer reads its secret
   afresh on each run and needs no restart; to make it use the rotated value at once, run
   `sudo systemctl start site-sync.service`. Restart a consumer residing in a devbox deliberately through its owning
   feature's procedure: a host switch does not restart devboxes.
5. Verify all consumers before revoking anything. For approval, submit a registered request and reject it from the
   approver's account; that exercises the proposal and its reactions without executing the command.
6. Revoke only the superseded token or device.

Rotating an approval bot does not rotate an alerts bot or an upkeep bot, and it requires no Matrix service restart.

### Revoke a Matrix credential

If a token is known or suspected to be disclosed, revoke it first rather than waiting for the orderly rotation. Approval
and notices using that credential remain unavailable until the replacement is deployed and their consumers have read
it.

The supported revocation routes are:

- **One token whose value is available:** call the client API `POST /_matrix/client/v3/logout` with that token as its
  bearer credential. This invalidates exactly that token and deletes any device associated with it. It also works for a
  deviceless token minted through the Admin API.
- **One device:** use the chat procedure's Admin API device deletion, `DELETE
  /_synapse/admin/v2/users/{user_id}/devices/{device_id}`. This invalidates access tokens associated with that device,
  but not deviceless tokens.
- **Every bot session:** deactivate the bot through the chat procedure, using Synapse's `POST
  /_synapse/admin/v1/deactivate/{user_id}` operation. Deactivation deletes the bot's devices, its own access tokens and
  its end-to-end encryption keys. It does **not** delete a deviceless token minted for the bot by an administrator,
  because Synapse records that token as belonging to the issuing administrator. Revoke each such token with `/logout`
  when its value is available, or have each issuing administrator perform `/logout/all`, which invalidates that
  administrator's own sessions as well as deviceless tokens they minted. Provision the replacement account and
  credentials before returning the channel to service.

Do not treat a fresh login as general revocation: reusing a device ID creates another token without invalidating the
device's older tokens. Likewise, `/logout/all` performed by the bot does not expire a deviceless token minted for it by
an administrator. A password change logs out the target's devices and target-owned tokens by default, but leaves
admin-minted deviceless tokens in place and is not a precise substitute for single-token revocation. The chat and
alerts procedures distinguish these cases. None of these revocation routes requires a Synapse restart.

## Revoke an agent's server access

Matrix credential revocation does not revoke an agent's SSH login. To withdraw that access, remove the read-only agent
login's public key from its entry in `fleet.nix`, merge the change, and switch every server where that login is
authorised immediately:

```sh
sudo nixos-rebuild switch --flake '<fleet-flake-reference>#<server>'
```

Repeat the switch for each affected server. Do not remove `fleet.people.<person>.fleetKey`: that is the person's own
admin key, not the read-only agents login. Do not wait for a server's nightly switch when revoking access.

Conversely, removing an SSH key does not rotate a disclosed Matrix bot token; perform both procedures when both kinds
of credential are involved.

## Administer while Matrix is down

Approval fails closed. While Matrix is unavailable, new decisions cannot arrive and unapproved requests are not
executed. The service logs Matrix errors and retries; it does not turn a pending request into an approved one.

An administrator does not wait for Matrix. Use your own workstation, your own account and your fleet key. SSH accepts
no passwords and no root login. Reach the server through its address in the fleet's address register, either directly
from its site or after connecting to that site's VPN. Where a server documents a public administration route, that
route can be used instead; no preconfigured SSH host aliases are assumed.

After logging in, use sudo and the owning service's ordinary administration procedure. Sudo asks for the admin's own
password. This direct route is the administrator's fallback, not permission to move a fleet key, its passphrase or a
sudo password onto a devbox.

Machine-specific local-console, physical-access and wake-on-LAN instructions belong in that machine's own README; do
not assume that a server has a remote console.

## Transient state and recovery

The request socket is `/run/approval/request.sock`; it is recreated at service start and is not persistent data. Its
directory stays when the service stops, because running boxes have that directory mounted.

The service's only persistent operational file is `/var/lib/approval/state.json`, in a root-only state directory. It
contains:

- each channel's bot, device and room identity and its Matrix sync cursor;
- request IDs, requesters, arguments and the resolved argument vector;
- proposal and decision event IDs, decisions, statuses and return codes;
- captured output and error text.

It does not contain the Matrix access token, which remains in the agenix secret. Request records have no automatic
expiry or pruning operation.

On startup, an approved request that had not started is executed. A request recorded as running when the service stopped
is marked failed with an unknown outcome; inspect the target before trying it again. Pending requests and their Matrix
proposal association remain in the state file. Matrix messages received before a channel's stored cursor are never
replayed as decisions.

**This state is not included in the nightly backup, and there is no backup or restore procedure for it.** Do not copy an
old state file onto a reinstalled service: restoring an approved record can run its command again, and restoring room
cursors can lose or misassociate decisions. After state loss, let the service start with empty state, verify its channel
setup, inspect the affected targets, and submit afresh only those commands that are still required. Old Matrix room
history is not a state restore mechanism.
