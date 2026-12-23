# Forge and GitHub tools

This module gives each devbox `gh` for GitHub and `tea` for the fleet's Forgejo. It also registers the optional
`use-github` and `use-forgejo` MCP servers and the approved, privileged forge actions on the host running the approval
service.

Use your own account and your own box token. Agents pushing as you provide the same accountability as a separate
agent identity without adding another identity to manage. There is no bot identity on a box. Nobody pushes directly
to `main`, including the repository owner.

GitHub work goes through `gh`; Forgejo work goes through `tea`. Search Forgejo code in
local clones rather than asking the forge for code search. Git and `tea` continue to work with the forge when
GitHub is unreachable.

In the commands below, `FORGE_HOST` is the forge's bare host name and `FORGE_URL` is its HTTPS base URL. The module
constructs that URL as `https://git.` followed by the fleet's domain. `APPROVAL_HOST` is the machine on which this
module and its approval service run.

## Mint the box tokens

Keep the box tokens separate from the stronger approval tokens on the approval host. A box token is used by Git, the
command-line clients and, where enabled, that provider's MCP server.

### Forgejo

Open your profile picture, then **Settings → Applications**. Under **Manage Access Tokens**, choose **Generate new
token**. Give the token a name that identifies the box and select:

- repository and organization access: **All (public, private, and limited)**;
- **Repository: read and write**;
- **Issue: read and write**;
- **User: read**, which `tea` needs to sign in;
- no **Organization** permission.

Repository write covers Git and LFS over HTTPS, branches, tags, pull requests and releases. Issue write covers issues and
their comments. Without User write the token can't delete a repository, add a key or change the account.

It can't create a repository through the API either, since Forgejo asks for User write there. The first push creates it
instead, private: `git push -u origin main` with `origin` set to `$FORGE_URL/<your login>/<new name>.git`.

Copy the token when it is displayed; it is not shown again. Forgejo user tokens have no expiry setting. The
Applications page is also where tokens are listed, regenerated and deleted.

Put the bare token, with no assignment or JSON around it, in:

```text
~/.config/forge-tools/forgejo-token
```

Keep the file readable only by your own user.

Use the forge's HTTPS remote for both Git and LFS. When Git asks for credentials,
authenticate as your own Forgejo account with this token as the password.

### GitHub

Open your profile picture, then **Settings → Developer settings → Personal access tokens → Fine-grained tokens →
Generate new token**. Name the token for the box, select yourself as resource owner and choose an expiration. Restrict
repository access to the repositories the box needs.

Grant:

- **Repository creation: read and write**;
- **Contents: read and write**, which also covers branches, tags and releases;
- **Issues: read and write**;
- **Pull requests: read and write**;
- **Actions: read**, for runs, results and logs;
- **Metadata: read**, which GitHub requires and normally selects automatically;
- no **Administration** permission.

A fine-grained token retains read-only access to public repositories, but it cannot contribute to a public repository
where you are not a member. Outside collaborators likewise cannot use one for organization repositories merely by
being outside collaborators; those cases require a classic token.

Copy the token and put its bare value in:

```text
~/.config/forge-tools/github-token
```

Keep the file readable only by your own user.

## Configure the box clients

### `gh`

Read the box token into `gh` and configure Git's HTTPS credential helper:

```sh
gh auth login --hostname github.com --with-token < "$HOME/.config/forge-tools/github-token"
gh auth setup-git
gh auth status --hostname github.com
```

GitHub recommends using `GH_TOKEN` directly for a fine-grained token if storing that token in `gh` causes confusing
behaviour with resources outside its repository selection.

Unless `GH_CONFIG_DIR` or `XDG_CONFIG_HOME` changes the location, `gh` keeps its configuration in `~/.config/gh/`. It
uses an operating-system credential store when one is available and otherwise falls back to plaintext token storage
in `hosts.yml`.

For `gh` commands targeting GitHub, `GH_TOKEN` takes precedence over `GITHUB_TOKEN`, and either environment token
takes precedence over the stored login. Git has no native reading of either variable; it reaches them only through the
`gh` credential helper installed by `gh auth setup-git`.

The box configuration sets `GH_TELEMETRY=false`, `GH_NO_UPDATE_NOTIFIER=1` and
`GH_NO_EXTENSION_UPDATE_NOTIFIER=1`, so CLI telemetry and update notifications make no requests.

### `tea`

`tea` reads the token from its environment, signs in and becomes Git's credential helper for the forge's HTTPS address:

```sh
GITEA_SERVER_TOKEN=$(cat "$HOME/.config/forge-tools/forgejo-token") \
  tea login add --name forge --url "$FORGE_URL" --git-credentials
tea login default forge
tea whoami
```

It keeps the login in `~/.config/tea/config.yml`, readable only by you. Always give the URL: without it `tea` signs in to its
makers' public host.

## Enable the MCP servers per project

Both servers are off by default so their tools do not consume context in projects that do not use them. Opt in by name
in the project's `.agents/mcp.json`:

```json
{
  "servers": {
    "use-forgejo": true,
    "use-github": true
  }
}
```

The file has only the `servers` object, and every value is a boolean. Omitted entries retain their box defaults. After
editing the selection, run:

```sh
project refresh
```

Restart the agent so that it reconnects its tool servers.

The wrappers accept credentials in this order:

| Server | Environment | Token file used when the environment is unset |
|---|---|---|
| `use-github` | `GITHUB_PERSONAL_ACCESS_TOKEN` | `~/.config/forge-tools/github-token` |
| `use-forgejo` | `GITEA_ACCESS_TOKEN`, then `GITEA_ACCESS_TOKEN_FILE` | `~/.config/forge-tools/forgejo-token` |

The Forgejo wrapper always passes the fleet's explicit forge URL as its host; it never sends the token to the Gitea
client's public default host. Both servers run as standard-input/output children of the agent and listen on no network
port.

The GitHub server is limited to its context, repository, issue, pull-request and Actions toolsets. The Forgejo entry
uses the Gitea MCP server's selected repository, branch, issue, pull-request, review, release, tag and search tools.
Its compatibility with every one of those operations on Forgejo has not been established. If a tool fails, use `tea`
for that operation and report the incompatibility rather than treating the tool's result as verified. The
packaged Forgejo-native `forgejo-mcp` server is the alternative if the Gitea server proves incompatible; it uses
`forgejo-mcp --transport stdio --url "$FORGE_URL"` and `FORGEJO_ACCESS_TOKEN`.

At the pinned versions, the local GitHub server uses a no-op metrics sink, and neither MCP server has an update check
or analytics to disable. A file written by an MCP
server stays inside the project and never overwrites an existing file.

## Rotate or revoke box credentials

Rotation must update every consumer: Git credentials, `gh`, `tea` and the MCP token file. Restart agents after
replacing a token so that new MCP child processes read it.

For an orderly Forgejo rotation, generate a second token with the same narrow permissions, deploy it everywhere, then
delete the old token on the Applications page. **Regenerate** also works, but immediately invalidates the old value
and displays its replacement only once. **Delete** revokes a token after confirmation.

For GitHub, generate a replacement fine-grained token with the same repository selection and permissions. Deploy it,
verify the clients, then delete the old token under **Settings → Developer settings → Personal access tokens →
Fine-grained tokens**. Do not rely on an in-place regeneration flow.

To replace the stored `gh` login without asking `gh` to revoke the hand-minted token:

```sh
gh auth logout --hostname github.com --no-revoke
gh auth login --hostname github.com --with-token < "$HOME/.config/forge-tools/github-token"
```

For a hand-minted personal access token, logout only removes the local login and warns that the token was not revoked.
Delete that token in GitHub's settings to revoke it.

For `tea`, run `tea login delete forge` and add the login again as above.

If a box or token is lost, revoke the provider token first; local cleanup cannot substitute for revocation. Then issue
new credentials rather than recovering the old values. Review accessible repositories for the residual actions listed
below, including branch protection, collaborators, visibility and releases on Forgejo.

## Actions that require approval

The following actions go through the approval service on `APPROVAL_HOST`: deleting a repository, branch or release;
merging into `main`; changing repository settings or collaborators; publishing a release; protecting `main` on GitHub;
and opening an issue through the approved GitHub command. They use the stronger tokens described below, never a token
stored on a box.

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
| `forge-main-merge-` | `provider repository pull-request-number` |
| `forge-release-delete-` | `provider repository release-id` |
| `forge-release-publish-` | `provider repository release-id` |
| `forge-repository-delete-` | `provider repository` |
| `forge-repository-settings-` | `provider repository settings-json-object` |
| `github-issue-open-` | `repository title body` |
| `github-main-protect-` | `repository` |

Here `provider` is `github` or `forgejo`, and `repository` is `owner/name`. Release IDs and pull-request numbers are
numeric. The merge command checks that the pull request actually targets `main`. The GitHub protection command requires
pull requests on `main`, blocks force pushes and deletion, and applies the rules to administrators too.

For a Forgejo collaborator, `permission` is `read`, `write` or `admin`. GitHub organization repositories accept `pull`,
`triage`, `moderate`, `push`, `maintain`, `admin` or a custom repository role accepted by GitHub. On GitHub personal
repositories the permission argument does not select a finer role. The registered argument accepts lowercase letters
only.

No verb is allowed to run unattended. The request executes only after that person approves it from their own Matrix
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

The approval tool needs neither the box token's **Repository creation** permission nor its **Actions** read access.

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

## What a stolen box token can still do

Approval does not make a box token read-only. With the permissions required for ordinary work, a stolen token can still:

- read the person's accessible private repositories;
- push branches and create repositories and tags;
- open, comment on and close issues and pull requests in the person's name;
- publish or delete a release;
- delete a branch that is not protected.

On GitHub, omitting **Administration** prevents the box token from deleting a repository, changing repository settings
or access, changing branch protection, or merging through protected `main`. Fine-grained-token restrictions limit its
use in other people's repositories as described above.

On Forgejo, an all-repositories owner token with Repository write can change repository settings: it can make a private
repository public, add a collaborator, or lift `main`'s protection and then merge. The box token has no User or
Organization permission, so it cannot call the repository-deletion route. Keep those broader account scopes off the box
token when replacing it.

Protect `main` on every repository for everyone, but do not mistake branch protection for revocation. Revoke a disclosed
box token at once and inspect the repositories and settings within its reach.

## State, loss and recovery

The box-side state is the token directory and the client configuration listed above:

```text
~/.config/forge-tools/
~/.config/gh/
~/.config/tea/
```

Devboxes are not backed up, and these credentials need no backup. After losing or rebuilding a box, revoke its old
provider tokens, mint replacements and repeat the client setup. Do not copy an approval token or an admin's fleet
private key onto the replacement box.

The MCP wrappers maintain no additional persistent state. Forge repositories, LFS objects and their server-side state
belong to the forge service and follow its backup procedure. Approval requests and their Matrix cursors belong to the
approval service, not to this module. The approval token files remain encrypted in the repository; restore their secret
material through the repository's secrets and machine-identity recovery procedures rather than keeping plaintext
copies.
