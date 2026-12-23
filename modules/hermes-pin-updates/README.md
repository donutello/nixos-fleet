# Pinned-version upkeep

This module runs the weekly pinned-version proposal. It scans each configured repository for versions marked
`pinned:`, commits safe bumps separately on one proposal branch per repository, opens a pull request, and posts the
summary in Matrix. An administrator reviews and merges every proposal. A repository is on GitHub or on the fleet's forge.

The upkeep account is separate from every chat-watch account. **It reads no chats:** it has no mail, Telegram or
chat-watch credentials, does not run the message store, and uses Matrix only to join its report room and send the
proposal summary. **It has no machine login:** no SSH key, sudo, server shell, admin fleet key or deployment
credential. It never switches, reboots or directly administers a machine. Merged changes reach machines through the
ordinary lock-update and installation jobs.

## Credentials and their limits

The service uses up to four independent credentials. None may be shared with a chat watch, an alerts bot, an approval bot,
a devbox or another application.

| Credential | Secret on the using host | What it authorizes |
|---|---|---|
| GitHub personal access token | `upkeep-github.age` | HTTPS Git operations and pull requests in the repositories assigned to the dedicated upkeep account |
| Forge access token | `upkeep-forge.age`, when a repository is on the forge | The same there; the forge itself keeps the account from merging |
| Matrix bot token and report room | `upkeep-matrix.age` | The full Matrix client authority of the dedicated report bot; room membership is the isolation boundary |
| AI gateway bearer token | `llm-upkeep.age` | Requests through the gateway as owner `upkeep` |

Declare each file in the fleet's `secrets/secrets.nix` as
`<using-host>/<secret-name>.age`, encrypted to that host's identity and every admin's fleet key. No other host and no
agent is a recipient. Follow the fleet's [secrets guide](../../secrets/README.md) when creating or re-encrypting the
files.

The GitHub, forge and gateway secrets each contain one nonempty line and nothing else. The Matrix secret is an assignment
file:

- `MATRIX_TOKEN`: the report bot's access token;
- `MATRIX_ROOM`: the room alias or room ID where proposals are posted;
- `MATRIX_HOMESERVER`: an optional direct Client-Server API base URL. Without it, the module uses
  `fleet.alerts.homeserver`. Do not use a bare server name that requires discovery.

Keep tokens out of Nix expressions, Git commits, command arguments and shell history.

## Forge account and token

Forgejo has no password sign-in here, so an administrator makes the account and its token on the forge's host, with the
[forge guide](../forgejo/README.md)'s `forgejo_cli`:

```sh
forgejo_cli admin user create --username upkeep --email upkeep@<domain> --random-password \
  --must-change-password=false
forgejo_cli admin user generate-access-token --username upkeep --token-name pins \
  --scopes write:repository,read:user --raw
```

Add the account as a collaborator with **write** access to the repositories it scans and to no other. Their `main` must be
protected as the [configuration builds](../config-builds/README.md#protecting-main) describe: then the account can push
branches and open pull requests, and can't merge them. To revoke the token, delete it in the forge as that account's
administrator, or suspend the account.

## GitHub account and token

### Repository access

Use a dedicated, non-admin GitHub user for upkeep. Give it access only to repositories this module scans. It needs no
organization ownership, repository administration, team administration, issue administration, release, package,
project or Actions authority.

For a repository owned by an organization, grant the account the **Write** repository role. Write is sufficient to
push proposal branches and open pull requests. Do not grant Maintain or Admin, and do not add the account to a
branch-protection or ruleset bypass list.

A repository owned by a personal account has no graded collaborator roles: its upkeep collaborator necessarily has
write access. The dedicated account's repository memberships therefore limit which repositories its token can reach.

Choose the token type from that ownership arrangement:

- **A dedicated collaborator on a personal-account repository:** use a personal access token **(classic)**. GitHub's
  documented fine-grained-token limitations do not cover this collaborator case. Grant scope `repo`, and add
  `workflow` only when a permitted proposal may change a file under `.github/workflows`. A classic token cannot be
  restricted to selected repositories, which is why the dedicated user must have access to nothing else.
- **A repository owned by the token owner, or by an organization in which the owner has the required access:** a
  **fine-grained** personal access token is preferred. Select only the proposal repositories and grant exactly:

  | Repository permission | Level |
  |---|---|
  | Contents | Read and write |
  | Metadata | Read |
  | Pull requests | Read and write |
  | Issues | None |
  | Actions | None |
  | Administration | None |
  | Workflows | Write only if proposals may edit workflow files |

  Leave every other permission unset. `gh api user` needs no additional permission. Contents covers clone and branch
  pushes; Pull requests covers creating, reading and updating the proposal. Actions is not the permission for editing
  workflow files and is not needed by this job.

Without the optional workflow grant, a proposal that changes a workflow file cannot be pushed. It must remain an
explained failed candidate rather than receiving a broader token automatically.

These permissions are the minimum that can perform the work, not a push-only capability. In particular, Contents
write also supplies the API permission used to merge a pull request. Branch protection and the operating procedure
below are therefore essential. The token must never be used to push a production branch, merge a proposal, alter
protection, create a release or run a deployment.

### Protect the production branches

Protect every branch named as a repository's production branch in `homelab.pinUpdates.repositories`:

1. Require a pull request before merging.
2. Require at least one approving review from an administrator other than the upkeep account. New commits after an
   approval must receive another review before merging.
3. Keep force pushes and branch deletion disabled.
4. Never give the upkeep account or its token a bypass.
5. On an organization repository, restrict direct pushes to the protected branch so the Write-role upkeep account is
   excluded. Give administrators their merge or bypass ability explicitly where the ruleset requires it.
6. On a personal-account repository, leave the owning administrator able to review and merge. Actor-specific bypass
   lists are not available there.

Require the repository's normal pull-request checks to pass before an administrator merges. The upkeep account does
not merge even after approval; the administrator performs the merge in GitHub.

### Mint the token

Sign in as the dedicated upkeep user and open **Settings → Developer settings → Personal access tokens**.

For a fine-grained token, create a token with a purpose-specific name, an expiration, the selected resource owner and
only the repository access and permissions listed above. Complete any organization approval or single-sign-on
authorization required for those resources.

For a classic token, create one with an expiration and only the scopes listed above. Copy the newly displayed value
directly into the host's `upkeep-github.age` secret; do not store it in another file.

Deploy the encrypted secret through the normal pull-request and host-switch process. The oneshot service reads it at
the start of each run, so no service restart is needed. A verification run is a real proposal run:

```sh
sudo systemctl start hermes-pin-updates.service
sudo journalctl -u hermes-pin-updates.service
```

It may push branches, open pull requests and post in Matrix.

## Matrix report bot

Create a dedicated, non-admin Matrix bot for these reports. Invite it only to the configured report room, as an
ordinary member allowed to send messages. It needs no Synapse administration right, room moderation power, encrypted
chat device or membership in anyone's watch, notices or alerts room.

Use the [chat account procedure](../matrix-synapse/README.md) to create the account and mint its token. The preferred
credential is the deviceless token returned by Synapse's Admin API login operation. Without an explicit expiry it does
not expire and does not appear in the bot's device list. Record which administrator issued it, because Synapse
attributes that token to the issuing administrator even though it authenticates as the bot.

A Matrix access token cannot be restricted to one room or to sending messages. It inherently carries the bot account's
full client-API authority; the legacy API has no room scope, and the newer authentication scopes do not provide one
either. A separate account, minimal room membership, ordinary power level and prompt revocation are therefore the
whole isolation mechanism. The running service itself only joins and sends; it does not sync or read room history.

After putting the token and room in `upkeep-matrix.age`, invite the bot from an account already allowed to invite room
members. The service joins when posting but cannot invite itself.

## AI gateway token

`homelab.aiGateway.hostTokenOwners = [ "upkeep" ]` registers a distinct gateway credential backed by the using host's
`llm-upkeep.age`. The gateway authenticates it as owner `upkeep` for access logging and removes that bearer credential
before forwarding a request upstream.

There is no administrative gateway token and no per-owner model restriction. Although this service is configured to
use the fleet's main model, **a stolen upkeep token can request every model registered on a gateway that accepts it**.
Its distinction from other owners provides independent rotation and revocation, not a model allowlist.

Mint the value locally; no external issuer is involved. Generate an independent opaque token with 32 random bytes,
encoded as hex, and store only that value in `llm-upkeep.age`:

```sh
read -rp 'Secret path relative to the fleet secrets directory: ' SECRET
TOKEN="$(openssl rand -hex 32)"
(
  cd secrets
  printf %s "$TOKEN" | agenix -e "$SECRET"
)
unset TOKEN SECRET
```

Use the secret path already assigned to this host and the fleet guide's explicit private-key option where needed.
After deployment, switch the using host. On every gateway that accepts the changed credential, restart the
authenticator and reload the edge:

```sh
sudo systemctl restart ai-gateway-auth.service
sudo systemctl reload nginx.service
sudo systemctl is-active ai-gateway-auth.service nginx.service
```

The authenticator reads token files only at process start. A host switch alone does not make it accept a new value.

## The weekly proposal

The timer runs every Sunday at 06:00 in the host's local time. It is persistent, so a missed run starts when the host
next starts. To inspect or run it:

```sh
sudo systemctl list-timers hermes-pin-updates.timer
sudo systemctl status hermes-pin-updates.service
sudo journalctl -u hermes-pin-updates.service
sudo systemctl start hermes-pin-updates.service
```

Each run uses a disposable checkout under the service's state directory. It fetches the configured production branch,
resets and cleans the checkout, and works from that branch. The checkout is never a second source of truth.

For each repository, the agent:

1. Finds declarations marked `pinned:` and ignores text that merely discusses the convention.
2. Checks the upstream location named by each mark and reads the candidate's release notes and intervening changes.
3. Identifies companion hashes, revisions, URLs, model files and individual flake-input lock entries that must move
   with a version.
4. Leaves unverifiable or incomplete candidates unchanged and reports why. It never weakens a signature or hash check,
   trusts a signing key for convenience, or replaces an immutable pin with a moving reference.
5. Makes the smallest complete change, runs the formatter and focused checks, and commits each independently
   revertable version separately.
6. Pushes only the run's proposal branch and opens at most one pull request against that repository's production
   branch. If that remote branch already exists, the run continues it instead of creating a duplicate.
7. Posts the proposal summary in Matrix. A run with no commits creates no branch or pull request.

Unmarked game-mod pins and every state version stay unchanged. A declaration marked report-only, a database major
version needing a data migration, and a checkpoint or comparable artifact needing a large download, conversion or
separate validation are reported without being bumped.

The summary and pull request name every old and new version, upstream-flagged breaking changes, checks and results,
report-only versions with their manual steps, and candidates left behind. The agent must not claim a check, commit,
branch or pull request it did not complete.

### Review and merge

1. Read the Matrix summary, then review the actual pull-request diff and its checks. Matrix is a notification, not the
   merge authority.
2. Remove the commit of any version that should stay behind. Independent commits allow one to be dropped or reverted
   without discarding the rest. Let the checks run again after editing the branch.
3. Complete report-only items separately when their manual migration, download, conversion or validation is planned.
   The weekly run does not perform those steps.
4. Merge the proposal as an administrator. The upkeep agent never merges it.
5. Let the normal automation carry the result. A configuration change follows that repository's production update; a
   base change reaches a fleet when its lock next moves along the configured release branch. The weekly service does
   not log in or switch anything.

Anyone may propose a pin change by hand at any time through the ordinary pull-request process. The weekly run is the
reminder and mechanical sweep, not exclusive ownership of those versions.

### Failed or interrupted runs

Inspect the journal and the repository before repeating a run. A partial run may already have pushed commits or opened a pull
request even if a later repository, the model request or Matrix delivery failed.

Matrix delivery is retried for about 90 seconds with one transaction ID per run date, so a lost response does not
produce a duplicate post. After that window the unit fails and records the last reply in its journal. There is no
second notification channel. The pull request remains the durable proposal record.

A repeated run on the same date continues the same remote proposal branch and reuses the Matrix transaction ID. Do
not open a replacement pull request merely because the first summary was not delivered.

## Rotate, revoke and replace credentials

### GitHub

For an orderly rotation, do not depend on token regeneration:

1. Leave the old token working and create a second token for the same dedicated user, with the same minimal repository
   selection and permissions.
2. Put the new value in `upkeep-github.age`, deploy it and switch the using host.
3. Start the service and confirm authentication, branch handling and pull-request reporting.
4. Delete the superseded token in the upkeep user's GitHub settings. A deleted, expired or revoked token cannot be
   restored.

For a disclosed token, delete it immediately in **Settings → Developer settings → Personal access tokens**, then mint
and deploy its replacement. Proposals cannot authenticate until replacement is complete. For an organization resource,
an organization owner can also revoke a fine-grained token's access to that organization. Tokens are revoked
automatically at expiration and after GitHub's documented period of prolonged non-use.

If the dedicated account itself is compromised or unrecoverable, create a replacement account, grant only the same
repository roles, mint a new token and deploy it. Remove the old account from every repository and delete its tokens.
Review any unmerged branches or pull requests it touched before using them.

Removing repository access does not delete the token, and deleting the token does not remove the account's repository
role. Do both when retiring the identity.

### Matrix

For an orderly rotation, mint a replacement token for the same bot, update `upkeep-matrix.age`, switch the host and
run the service to verify posting. Then revoke only the superseded token. No Synapse restart or approval-service
restart is required.

Use the revocation procedures in the [chat](../matrix-synapse/README.md) and
[alerts](../matrix-alerts/README.md) guides:

- **One known token:** call `POST /_matrix/client/v3/logout` with that token as its bearer credential. This also
  revokes a deviceless Admin API token.
- **One device-backed login:** positively identify and delete only that device through Synapse's Admin API. Device
  deletion does not revoke a deviceless token.
- **Every bot-owned session:** deactivate the bot. This deletes its devices, its own tokens and its encryption keys,
  but does not revoke a deviceless token that Synapse attributes to an issuing administrator.
- **Admin-minted deviceless tokens whose values are unavailable:** have each issuing administrator call
  `POST /_matrix/client/v3/logout/all`. This also logs out that administrator's own sessions. Provision a fresh bot
  and token before returning reports to service.

Removing the bot from the room stops posting there but does not revoke its token. After compromise, revoke first;
do not wait for an orderly rotation. If replacing the account, invite the fresh bot only to the report room and update
the complete Matrix secret.

### AI gateway

For rotation, generate an independent replacement, update `llm-upkeep.age`, deploy it, restart every accepting
authenticator and reload every accepting edge as above. Verify the upkeep consumer. A single credential file cannot
hold overlapping old and new values, so schedule the client changeover with that interruption in mind.

For permanent revocation without an immediate replacement, put an independently generated value that is disclosed to
no client in the secret, deploy it and restart or reload both gateway units. This preserves the entry for later
reissue while making the exposed value useless.

Revocation applies to new requests. A graceful edge reload does not terminate a response already streaming on an old
worker, so an in-flight answer can continue until it finishes.

If an admin fleet key is lost, the other admin re-encrypts the affected secrets to the replacement key. If a
replacement host receives a new machine identity, re-encrypt its upkeep files to that identity before switching
it. These operations do not require any old upkeep checkout or runtime state.

## Recover checkouts, state or a host

GitHub and the forge hold the repositories, proposal branches and pull requests; the fleet repository holds the encrypted
credentials. The service's local files are all disposable:

- `work/` contains cleanable Git checkouts;
- `logs/` contains run reports that can be reconstructed from the journal and pull requests;
- the remaining files are generated agent configuration, caches and temporary runtime data.

If one checkout is corrupt, stop the service, remove only that repository's directory under
`/var/lib/hermes-pin-updates/work/`, and start the service. It clones afresh and continues an already-published remote
proposal branch where one exists. If the entire state directory is lost, start the service and let its state-directory
setup recreate it.

After a host reinstall, restore or re-encrypt only the declared agenix secrets as required by the new host identity.
No checkout, agent session, Matrix cursor, report history or other runtime file needs to be copied back.

**No local state of this module needs backup or restoration.** Do not add its state directory to the nightly backup.
