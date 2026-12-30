# Forge and GitHub tools

Agents read, push branches and propose; their person accepts every change. This module gives each devbox the `propose-changes`
tool server for that, and registers the approved, privileged forge actions on the host running the approval service.

**No token for GitHub or the forge is on a box.** Anything a box holds, an agent can use from its shell, whatever its tools
leave out. So `propose.py` runs on the approval host, once per request, with the person's tokens, and decides what is done. A
box has only a socket to it, its own person's, at `/run/propose-changes/socket`.

| Tool | What it does |
|---|---|
| `read` | A GET of the provider's API: repositories, files, issues, pull requests, checks. Not webhooks, keys, or CI secrets and variables |
| `fetch_branch` | Fetches a branch into a checkout, which has no login of its own for private repositories |
| `create_repository` | Creates a private repository of the person's own |
| `push_branch` | Pushes a commit from a checkout to a branch, never by force. Not to the default branch, `main` or `master` of a [protected repository](#protected-repositories) |
| `open_pull_request`, `comment`, `open_issue`, `edit` | Work on pull requests and issues |
| `ask_to_merge` | Sends the merge to the person's notices room, with the pull request's title, link and commit |

All of them write only to the person's own repositories. The agents act in the person's name; there is no bot identity.

`propose.py` is the boundary: what it accepts, a controlled box can do. After a change to it, run `test_propose.py`. The tool
server `server.py` runs on the box and protects nothing.

`gh` and `tea` are on a box for a person who signs in there. That login is then in the agents' hands too.

## Actions that require approval

The following actions go through the approval service on `APPROVAL_HOST`: deleting a repository, branch or release;
merging into the default branch; changing repository settings or collaborators; publishing a release; protecting `main`
on GitHub; and opening an issue through the approved GitHub command. They use the tokens described below, which are
never stored on a box.

Inside the box, submit:

```text
approval-request APPROVAL_HOST VERB [ARGUMENT ...]
```

Each verb ends in the responsible person's name, which is their key in `fleet.people`:

| Verb before the person's suffix | Arguments |
|---|---|
| `forge-branch-delete-` | `provider repository branch` |
| `forge-collaborator-add-` | `provider repository collaborator permission` |
| `forge-collaborator-remove-` | `provider repository collaborator` |
| `forge-main-merge-` | `provider repository pull-request-number commit link title` |
| `forge-release-delete-` | `provider repository release-id` |
| `forge-release-publish-` | `provider repository release-id` |
| `forge-repository-delete-` | `provider repository` |
| `forge-repository-settings-` | `provider repository settings-json-object` |
| `github-issue-open-` | `repository title body` |
| `github-main-protect-` | `repository` |

Here `provider` is `github` or `forgejo`, and `repository` is `owner/name`. Release IDs and pull-request numbers are
numeric. The merge command merges only if the title, link and commit are still the ones shown, and only into the default branch. The GitHub protection command requires
pull requests on `main`, blocks force pushes and deletion, and applies the rules to administrators too.

For a Forgejo collaborator, `permission` is `read`, `write` or `admin`. GitHub organization repositories accept `pull`,
`triage`, `moderate`, `push`, `maintain`, `admin` or a custom repository role accepted by GitHub. On GitHub personal
repositories the permission argument does not select a finer role. The registered argument accepts lowercase letters
only.

Every verb waits: the request executes only after that person approves it from their own Matrix
account in their notices room; rejection or no answer executes nothing. See the
[approval procedure](../matrix-approval/README.md) for replies, request IDs and failure behaviour.

## Mint and deploy the approval tokens

The approval tool reads one bare API token from each agenix secret. A trailing newline is accepted; an assignment file
or JSON object is not.

For each person in `fleet.people`, declare these files in the fleet's secrets list:

| Credential | Secret file |
|---|---|
| Forgejo | `<approval-host>/forge-approval-<person>.age` |
| GitHub | `<approval-host>/github-approval-<person>.age` |

Each file opens on the approval host and for the admins' fleet keys. Its plaintext must never be copied to a devbox.

### Forgejo approval token

Mint the token in that person's own Forgejo Applications page. Select **All (public, private, and limited)** and grant:

- **Repository: read and write**;
- **User: read and write** for deletion of repositories owned by that account;
- **Organization: read and write** as well where organization-owned repositories are in scope.

The account must own or administer every target repository. Repository write covers branch deletion, pull-request
merges, release deletion or publication, settings and collaborator routes, while the account's owner or administrator
right is also checked. Repository deletion additionally requires the User or Organization scope as appropriate.

Do not restrict this token to selected repositories. Such a token cannot perform repository deletion, administrative
settings changes or collaborator changes, even where its owner could perform them.

### GitHub approval token

For approved actions on the person's own repositories, create a fine-grained token with the person as resource owner
and restrict it to repositories on which those actions may run. Grant:

- **Administration: read and write**, for repository deletion, settings, collaborators and branch protection;
- **Contents: read and write**, for branch deletion, merging and release deletion or publication;
- **Pull requests: read and write**, for reading and operating on pull requests;
- **Issues: read and write** where `github-issue-open-` must operate in a repository accessible to that token.

`propose-changes` uses the same token, and reads CI runs with **Actions: read**.

A fine-grained token cannot open an issue in an unrelated owner's public repository. That approved operation requires
a classic personal access token instead: `public_repo` is the narrowest classic scope granting write access to public
repositories, while `repo` is the wider alternative that also covers private repositories. Do not assume that a token
minted only for third-party issue creation also has the rights required by the other approved verbs.

### Replace or revoke an approval token

For an orderly replacement, mint a second token with the required rights. Put only its bare value into the appropriate
age file using the [secrets guide](../../secrets/README.md), run the repository checks, and merge the change. Then
activate it on the approval host:

```sh
sudo nixos-rebuild switch --flake '<fleet-flake-reference>#<approval-host>'
```

The approval tool reads its token when handling an invocation, so a token-only replacement needs no approval-service
restart. Verify the approved path before deleting the superseded token in Forgejo or GitHub.

If disclosure is suspected, revoke the old token at its provider immediately, then deploy its replacement. Do not wait
for the host's nightly switch. These tokens are independent of the Matrix bot credentials and of the agents' read-only
server logins.

## What a controlled box can still do

- read the person's private repositories;
- push branches, and move forward those that exist, which starts the repository's CI for them;
- open, change, comment on and close issues and pull requests in the person's name.

It can create private repositories, and push to the default branch of those of the person's own that aren't protected.
It can't merge, force a push, delete, publish, or change settings.

## Protected repositories

Where a default branch is what something runs, it moves only by a merge the person approves. The fleet's own
repository (`configRepository` in `fleet.nix`) is always protected. Name the others there too:

```nix
protectedRepositories = [ "owner/name" ];
```

The service tells a stable branch by its being the default one (or `main` or `master`), so keep it so.

## State, loss and recovery

The box holds no state for this. The tokens are encrypted in the fleet's repository and are restored with its other secrets.
Repositories belong to the forge service and follow its backup procedure; approval requests belong to the approval service.
