# Agents' sites

Agents publish sites at `https://<name>.<agent-sites-domain>`, where the domain is `fleet.agentSites.domain`. Public
sites also answer at `<agent-sites-domain>:<port>` on the LAN, with nginx on the sites host answering that port. The
sites box is a container on the host named by `fleet.agentSites.host`; its SSH service is reached as `sites` on
`fleet.agentSites.port`. Each devbox uses its own key, and the key—not a name supplied by the client—identifies the
site owner.

Use the [web runbook](../nginx-edge/README.md) for certificates and nginx, and the
[sites-login runbook](../devbox-sites-login/README.md) for the shared sign-in, account resets, suspension and
restoration. The socket and file boundaries below implement [ADR-0018](../docs/decisions/ADR-0018-sites-own-sockets.md).

## Fleet settings

The importing host must set:

- `homelab.agentSites.externalInterface`: the interface on which the host receives connections to the sites' public
  port range.
- `homelab.agentSites.hostAddress`: the host's bare IPv4 address on the private sites veth. The container uses this as
  its gateway.
- `homelab.agentSites.localAddress`: the container's own bare IPv4 address on that veth.
- `homelab.agentSites.imageLimits.cpus` and `.memory`: how many processors and how much memory each image site may
  use. systemd enforces them on the site's unit.
- `homelab.agentSites.subordinateRange.start` and `.size`: the first container-local subordinate ID and the allocation
  size for each image site. The whole range must fit within the container's user-namespace window.
- `homelab.agentSites.reservedNames`: every service label under `fleet.domain` that agents must not take, except
  labels already present in this host's `homelab.proxy`. The module adds the local proxy labels itself; labels used
  only by other hosts belong in this list.

Authorize each devbox with `homelab.agentSites.pushKeys.<person>`. The attribute name must be a person in
`fleet.people`. Repository deploy keys and collaborator tokens are configured separately below.

The `nginx-edge` module declares the read-only `homelab.agentSites.portRange` and `homelab.agentSites.mapFile`
options. The generated routing map is `/var/lib/agent-sites/nginx/upstreams.conf`. The sites module forwards the SSH
port to the container and gives the container name resolution and outbound routing. The host's nginx listens on the
allocated LAN ports; launched applications never do. The router still forwards only that range, and only toward the
sites box.

For every person in `fleet.people`, provide `agent-notice-<person>.age` in the sites host's directory in the fleet's
secrets repository. It is an environment file containing:

- `DEVBOX_NOTIFY_HOMESERVER`
- `DEVBOX_NOTIFY_TOKEN`
- `DEVBOX_NOTIFY_ROOM`

These are the credentials for that person's notices room. The sites host reads them only to deliver new account
invitations.

## State, persistence and loss

A site's durable state is its register entry, pushed content, kept files, any pushed image and its PostgreSQL
database:

| State | Location inside the sites box | What it holds |
|---|---|---|
| Register | `/var/lib/agent-sites/register/sites.json` | Names, ports, owners, launch details, source folders, deployment kind, visibility, requested viewers and end times |
| Pushed files | `/var/lib/agent-sites/pushed/<name>` | The directory tree replaced by each directory push |
| Kept files | `/var/lib/agent-sites/kept/<name>` | Files the running site writes, also available as `SITE_DATA_DIR` |
| Image archive and metadata | `/var/lib/agent-sites/images/` | The streamed image archive and the immutable image ID loaded from it |
| Database | The box's PostgreSQL data directory | One database and one login named after each site |

The container's persistent storage is under `/var/lib/nixos-containers/sites` on the sites host. Per-site users,
subordinate-ID allocations, enabled units, Podman's loaded images, the host's nginx maps, Dex callbacks and access
maps are derived from the register and can be created again. They are not independent copies to restore.

The sites host also keeps `/var/lib/agent-sites/sync-state.json` for route comparison, resolved account identities,
repository collaborators and undelivered account invitations. Losing it causes the derived maps to be rebuilt and
repository collaborators to be fetched again. If it held an undelivered invitation, issue another reset link through
the sites-login runbook.

A site survives sleep, a box reboot and a sites-host configuration switch until it expires or is removed. A host
switch does not restart the box or restart its lifetime clock. `site give` also preserves the site's files, image,
database and register entry; only `site rm` or expiry deletes them.

The register is in the nightly backup, as the list of what to push again. **Nothing else of this state is backed up.**
After losing the box or its storage:

1. Restore the shared Kanidm accounts separately if they were also lost. GitHub and Forgejo accounts remain with
   their respective services; do not restore an identity-provider database into Dex.
2. Redeploy the sites configuration to obtain an empty, working box.
3. Read the restored register for the names, source folders and viewers. Push each site again from its source or image archive, then restore its visibility, viewers and chosen lifetime.
4. Let the sites service recreate the per-site database, login, user, image, nginx route, Dex callback and access
   entries. Repository collaborators are fetched again on the next repository deploy.

Lost database contents and kept files are unrecoverable. A repush recreates the site, not their contents, and a site
may receive a different port. Do not put an old register or nginx map in place as a substitute for pushing the sites
again.

## Publish and manage a directory site

Run `site list` before choosing a name. It reads the live register from the box on every invocation, shows the
caller's sites with their addresses, source folders, requested viewers and end times, and lists names already taken
by anyone's site or by a service under the fleet's main domain.

The devbox command surface is:

| Command | Effect |
|---|---|
| `site push <dir> [name] [--command <command>]` | Publish the directory under the folder's name, or under the supplied name. The launch command must follow the socket contract below. |
| `site push <dir> [name] --for 3d` | Publish with an explicit lifetime. |
| `site push <dir> [name] --keep` | Keep the site until somebody removes it. |
| `site list` | Read the live register and the taken names. |
| `site set <name> [--public \| --private] [--viewer <account>]... [--for <duration> \| --keep]` | Replace visibility, viewers or lifetime without pushing again. At least one change is required. |
| `site give <name>` | Stop the site and free its port without deleting its files, image, database or register entry. |
| `site rm <name>` | Stop the site and delete its files, image, database and registrations. |
| `site check <name>` | Open the site's first page, waking it, and show the answer and what the site printed. |
| `site agent <name> <path> [--data <file>]` | Send one request to the site's agent channel. |
| `site db <name>` | Open a running site's database for read-only inspection. |

A directory push records the launch command and source folder and transfers the directory as an uncompressed PAX tar
stream. The sites-host service then creates the site's user, database and login if necessary and starts its listener.
The command runs as the site's own user from its pushed directory.

Its environment supplies `DATABASE_URL`, `PGHOST`, `PGUSER`, `PGDATABASE`, `SITE_AGENT_SOCKET`, `SITE_DATA_DIR`,
`SITE_NAME`, `SITE_OWNER`, `SITE_PORT`, `SITE_PUBLIC`, `SITE_SOCKET` and `SITE_VIEWERS`. `SITE_PORT` records the
site's allocated external port; it is not an address on which the application may listen.

The launch command must:

1. Serve the site's ordinary web application on the Unix socket named by `$SITE_SOCKET`.
2. Serve every agent-only route on the separate Unix socket named by `$SITE_AGENT_SOCKET`, never on the ordinary web
   socket. A site with no agent channel need not create that socket.
3. Open no TCP or UDP listener, including one on loopback. The box's firewall lets nobody reach one.
4. Treat a request as its agent's only when it arrived through `$SITE_AGENT_SOCKET`. A loopback source, a local
   process or a caller-supplied header proves nothing.

Without `--command` the folder is served as it is, by an nginx of the site's own (`serve-folder`) that sleeps and wakes with
the site. It doesn't answer for files whose names start with a dot, and it has no agent channel.

The command refuses a folder that holds `.git`, `.env`, `.envrc`, `.direnv`, `.venv` or `node_modules`, since a site serves
its whole tree.

A later push swaps in the new tree as a whole, so no visitor gets half of each, and replaces nothing else. It does not
replace or empty the database or kept files. A push after `site give` starts the site again with that existing data and
allocates a port if needed.

A lifetime given with `--for` is a positive integer followed by `s`, `m`, `h`, `d` or `w`. `--keep` and `--for` are
mutually exclusive. Visibility, viewers and lifetime can be set at push time or changed later without pushing the
files again. Repeated `--viewer` options supply the complete replacement viewer list, not additions to the existing
one. Check the resulting register entry with `site list`.

## Socket, file and process walls

Each site has its own runtime directory, `/run/agent-sites/<name>`, containing three distinct sockets:

| Socket | Purpose |
|---|---|
| `web.sock` | The supervisor's front web socket. Both named HTTPS routes and public LAN nginx listeners connect here. |
| `server.sock` | The application's ordinary web listener, passed as `$SITE_SOCKET`. The supervisor connects it to `web.sock`. |
| `agent.sock` | The application's agent-only listener, passed as `$SITE_AGENT_SOCKET`. It is never published through nginx. |

The per-site directory is accessible to the site's own user. An access rule lets nginx traverse it to reach
`web.sock`, and lets the box's `sites` login reach `agent.sock`; other sites can do neither. The agent socket, when
the application creates it, is owned by the site's user and the box login's group. Directory permissions, rather than
a guessable socket path, are the boundary.

The supervisor removes stale application sockets before a launch and waits for `$SITE_SOCKET` before proxying web
traffic. Creating `$SITE_AGENT_SOCKET` is the application's responsibility; the supervisor does not provide an agent
application or invent one for a static site.

Other walls are independent of the sockets:

- The application runs as its own system user. Its pushed files, kept files and image metadata are readable by that
  user alone, apart from the box service that installs them. There is no group shared by all sites for reading one
  another's content.
- Its database login authenticates by that same Unix user over the box's local PostgreSQL socket and can connect only
  to its own database.
- Its service has a read-only system, a private temporary directory, no new privileges and a private device view. It
  may write only to its kept folder and runtime folder. Image sites additionally receive the userspace-networking
  device needed for outbound connectivity. An image site's unit lets programs gain privileges, which Podman needs,
  and carries the processor and memory limits. The image sees the box's process list, as a folder site does.
- The box's firewall lets nothing reach a port a site opens, from outside or from another site. Outbound connections
  remain allowed, so a site may call a local model or an outside service.
- An image site runs through rootless Podman as the site's own user. Its runtime directory is mounted into the image,
  so it follows the same socket contract; no container port is published.

### Call the agent channel

For a personal push key, the confirmed box action is:

```text
agent <name>
```

Send it as the remote command over the same forced-command SSH connection used for the other box actions. A
repository deploy key cannot use this channel, and a personal key can use it only for an active, unexpired site owned
by that key's person.

The transport is one raw byte stream per connection:

1. Write the complete request to SSH standard input.
2. Close the request's write side. The box passes on what it read up to there, but keeps its own side towards the site
   open, so the request has to say `Connection: close`.
3. Read the response from SSH standard output until the site closes the connection.

The box adds no HTTP parsing, length prefix or other framing. The request also wakes a sleeping site and keeps it awake until
the answer is through.

From a devbox, `site agent <name> <path> [--data <file>]` sends one HTTP request this way and prints the answer.

## Names, ports and the nginx safety boundary

Every site name is exactly one DNS label: lowercase letters and digits, with single hyphens only between those
characters, and at most 63 characters long. It must not be a name reserved for a service under `fleet.domain`, and
one person cannot take another person's existing site name. One wildcard DNS record and certificate therefore cover
every site and preview; creating one requests no new certificate or DNS record.

The box allocates ports from `homelab.agentSites.portRange.from` through `homelab.agentSites.portRange.to`. The
sites-host service publishes only entries with valid names, owners, viewer requests and ports in that range. An
unknown or invalid name receives `404`; it is never routed to another site.

The box never writes nginx configuration. Its forced SSH command changes only the register. On the sites host,
`site-sync.service`, triggered by `site-sync.timer`, validates the register, resolves access, writes the routing and
access maps atomically, tests nginx and reloads it. A successful push can therefore precede its published route by a
short synchronization interval.

The only nginx routing map is:

```text
/var/lib/agent-sites/nginx/upstreams.conf
```

Do not edit it from the box or use it as an agent-writable register. For diagnostics, read the generated map and
nginx's logs without changing their ownership or permissions.

For each active public site, the generated LAN configuration adds an nginx server listening on that site's allocated
port and proxying to its `web.sock`. A private site gets no LAN listener and answers only through its HTTPS name. In
both cases the application itself binds no port. The router forwards only the sites' port range and only toward the
box.

## Sleeping and awake sites

An ordinary site sleeps while nobody visits. Its supervisor and `web.sock` remain registered, but its application
starts on the first connection and stops after about 15 minutes without a connection. Sleeping does not remove pushed
files, kept files, the image or the database.

The first visit waits while the application starts. The launcher allows up to ten seconds for `$SITE_SOCKET` to
accept a Unix connection and returns `503` if startup fails or takes longer. A slow application must be fixed or
deployed awake rather than treated as continuously available.

An awake site's application starts with its listener and is not stopped for idleness. A scheduled job or a site
holding a live connection must be deployed awake. A project's `main` deployment is always awake. Kept and awake are
independent: awake controls the process, while keeping controls expiry.

## Repository deployments and image sites

A repository deploy key lets a project's CI deploy only that repository's sites. The forced SSH command supplies the
owner, forge and repository; the client cannot substitute another owner or repository. With such a key, the box
accepts only `main` and preview pushes. It cannot open a database shell, use the agent channel or manage another
repository's sites.

For a repository whose project component is `<project>`:

- A `main` deploy is named `<project>`, is always awake and is kept until explicitly removed. It may be public or
  private.
- A preview for pull request `<number>` is named `<project>-pr<number>`. It is private and cannot be made public.
- The repository's project component, converted to lowercase, must itself be a valid site label.

The project workflow removes a preview with the box's `rm` action when its `preview` label is removed or its pull
request closes. The box does not receive forge pull-request events, so ordinary expiry is not a substitute for that
cleanup. Unless removed earlier or given another lifetime, a preview still expires like an ordinary temporary site.

A private `main` deploy or preview admits its owner, its named viewers and the repository's stored collaborators. At
each deploy, the sites service asks the relevant forge for the collaborator list and stores immutable account IDs
with the site. Someone added to the repository gets access from its next push; someone removed loses collaborator
access then, unless independently named as a viewer. Requests from visitors never call GitHub or Forgejo.

### Push an image

Build or load the image on the CI worker and save exactly one image in an archive Podman can load. The recommended
invocation is:

```sh
podman save --format docker-archive -o <file>.tar <image>
```

Do not use Podman's multi-image archive option. An OCI-archive tar is also accepted, but the box requires the load to
produce exactly one image.

The deploy job streams that archive itself, byte for byte, as SSH standard input. It is not a tar stream of a
directory and no registry is involved. The remote box action for a `main` image deploy has this form:

```text
push <project> --main --image [visibility and viewer options]
```

A preview has this form:

```text
push <project>-pr<number> --preview <number> --image [viewer options]
```

A non-`main` image deployment may also include `--awake`, `--for <duration>` or `--keep`. An image push takes neither
`--command` nor `--source`. These are arguments to the box's `push` action, not additional options of the devbox-side
`site` wrapper.

The box loads the archive with Podman as the site's own user and records the immutable image ID. It runs the image
with Podman inside the sites container, with the configured processor and memory limits, without pulling at launch
and without publishing a network port. The image receives the same site and database environment as a directory site.
Its kept folder is mounted at `/site-data`, and the box's PostgreSQL socket is available for its own database. The
application must serve ordinary web traffic on `$SITE_SOCKET` and any agent-only routes on `$SITE_AGENT_SOCKET`.

## End a site

Unless another lifetime was selected or the site was kept, it ends one week after its last push. Changing files is
not required to change its lifetime. A `main` deploy has no expiry.

`site give` is the reversible pause: it stops the site and frees its port but retains its pushed files, kept files,
image, database and register entry. Its existing end time still applies.

`site rm <name>` and expiry have the same final effect. At synchronization, the sites-host service removes:

- the site's address from Dex and its generated access and viewer lists;
- the pushed and kept files, image archive, loaded image and image metadata;
- the site's database and database login;
- its per-site user, subordinate-ID allocation and running unit;
- its name and port from the register; and
- its nginx route, LAN listener and access entries.

The identity-provider registration is removed first, then the box's data. If the first fails, the data is deleted all
the same, and the removal is retried rather than reported as complete. Nothing of the site remains on the box or in the
sites login. People named by the site and repository collaborators keep their accounts, because those accounts may serve
other sites.

## Who may see a site

A new site is private to its owner. Its agent can make it public or name individual viewers, either when pushing or
later. Public sites skip the sign-in and viewer checks. For a private site, nginx validates the site's own
oauth2-proxy cookie and asks the local checker whether the visitor is on that site's access list. Private `main`
deploys and previews additionally check the stored repository collaborators.

The shared sign-in at `https://sites-login.<fleet.domain>` uses Dex to offer GitHub, the fleet's Forgejo and Kanidm.
It is under the services' domain, not the agents' domain, so no agent-controlled site shares its cookies or web
origin. GitHub and Forgejo visitors receive no account elsewhere in the fleet. Each site has its own callback and
cookie; nginx removes that cookie before proxying. The site keeps no login database of its own and receives the
visitor's immutable account ID and preferred name in `X-Site-Account-Number` and `X-Site-Account-Name`.

Authorization stores stable identities in the forms `github-<number>`, `forgejo-<number>` and `kanidm-<uuid>`. It
never relies on a mutable login name. Consequently, renaming an account does not transfer its access to somebody who
later takes the old name.

### Name a visitor

A person names visitors by their current account name when pushing or with `site set`:

```sh
site set <name> --viewer github:<github-login>
site set <name> --viewer forgejo:<forgejo-login>
site set <name> --viewer kanidm:<kanidm-short-name>
```

A bare `<kanidm-short-name>` is equivalent to the Kanidm form. Repeat `--viewer` for every viewer in the complete
replacement list. The sites service resolves each supplied name once and stores the resulting kind and immutable
account ID for authorization.

To invite somebody who has none of the three accounts, name a Kanidm short name. The sites service creates that
person in no service group and sends a one-time credential-setup link, valid for one day, to the site owner's Matrix
notices room. The owner forwards it privately to the new person, who sets a passkey or a password and one-time code.
If the link expires, issue another through the sites-login runbook. An unresolved GitHub or Forgejo login is an
error, not an invitation.

Removing a viewer takes effect at the next per-request authorization check after synchronization, even if their
browser still has a valid cookie. Removing or expiring a site does not remove any person's account. Account
suspension and emergency cookie invalidation are covered by the sites-login runbook.

## Inspect a site's database

Each running site connects over the box's local PostgreSQL socket as its own login and can open only its own database.
The box's SSH login cannot create or drop databases.

The site's owner can inspect an active site with:

```sh
site db <name>
```

This opens `psql` over the local socket as the site's own user, in sessions that start read-only; a deliberate
`SET default_transaction_read_only = off` lifts that. The command refuses a site owned by somebody else, an inactive site or one
already marked for removal. A repository deploy key cannot use it.

Nothing logs into this PostgreSQL cluster from outside the box.

## Add, rotate or revoke a devbox key

Each person's devbox has a dedicated sites key pair. Generate a new Ed25519 pair on that person's devbox for
rotation, keep its private half only on that devbox, and never substitute an admin fleet key or another devbox's
credential. Only the public half enters the repository.

Set the public key as `homelab.agentSites.pushKeys.<person>`. For rotation, replace that person's previous public
key; for revocation, remove the attribute. A single value cannot overlap old and new keys, so have the replacement
private key ready before applying a rotation.

Apply the change on the sites host without restarting the container:

```sh
sudo nixos-rebuild switch
sudo systemctl reload container@sites
```

The reload activates the new container configuration and regenerates the `sites` account's authorized-keys file.
Addition, rotation and revocation take effect for the next SSH login; removing a key does not terminate a connection
that is already open. If the same switch changed other container units, the activation applies those changes too and
may restart exactly those changed units. Do not restart the container merely to apply a key change.

Verify an addition or rotation with `site list` from the devbox; after revocation, the old key must no longer open a
new connection. The key grants only the forced `site-box` command as the container's `sites` user. It supplies no
general shell, forwarding, sudo access, database-creation right or access to nginx and other sites-host services.

## Add, rotate or revoke a repository deploy key

Generate a dedicated Ed25519 key pair for one repository. Store the private half only in that repository's CI secrets
and put only the public half in the fleet configuration. Each entry in `homelab.agentSites.deployKeys` has:

- `forge`: `github` or `forgejo`;
- `owner`: the person in `fleet.people` whose identity the deployment counts as;
- `repository`: `<owner>/<repository>` on that forge; and
- `key`: the complete SSH public key.

The attribute name only distinguishes key entries. Add an entry to authorize a repository and remove it to revoke
that repository's deploy access. Apply either change with the same non-restarting procedure:

```sh
sudo nixos-rebuild switch
sudo systemctl reload container@sites
```

For rotation without a deployment gap, add the replacement as a second entry with the same owner, forge and
repository, update the repository's CI secret and verify a deployment. Then remove the old entry and apply the
configuration again. Revocation affects new SSH connections, not one already open.

Revoking a key stops future deployments but does not delete sites already deployed. Remove those separately where
required; in particular, a kept `main` deploy remains until `site rm` or the repository's `rm` action removes it.
Verify that the key can list only its own repository's sites and cannot open `site db`.

## Repository collaborator tokens

The sites service needs one read-only token per forge to list repository collaborators at deployment time. These are
separate from the login module's visitor-resolution tokens: those resolve public account names and do not need
repository access. Do not broaden a login token or share one credential between the two jobs.

For each forge, the importing fleet must:

1. Mint the token as described below.
2. Store the bare token, without an assignment or surrounding whitespace, in its own agenix file for the sites host
   and admins.
3. Declare the corresponding `age.secrets` entry.
4. Set `homelab.agentSites.collaboratorTokens.github` or `.forgejo` to that entry's `.path`.

The module declares neither secret nor supplies a default path.

### GitHub

Use a dedicated machine account and add it to every repository that may deploy. GitHub's collaborator endpoint
answers only when that account has write, maintain or admin privileges on the repository; for an
organization-owned repository it must also be an organization member. This repository role is an endpoint
requirement and is separate from the token's permissions.

Create a fine-grained personal access token under the machine account's **Settings → Developer settings → Personal
access tokens → Fine-grained tokens**. Select the minimal repository set and grant only **Metadata: Read-only**. Set
an expiration and record its renewal date with the fleet's other credential maintenance. A fine-grained token is
limited to resources owned by one user or organization, so the selected token and repository set must cover every
repository that will deploy.

The token is shown once. Put it directly into its agenix file without printing it into CI output, a ticket or chat.
Revoke it on the same GitHub page with **Delete**.

### Forgejo

Use a dedicated machine account with read access to each repository that may deploy; this endpoint requires no write
role. In that account's **Settings → Applications → Access tokens**, generate a token with only the
`read:repository` scope. Restrict it to the specific repositories where the forge offers that option. A scope is
required even for public repositories.

Copy the token when it is shown and store it directly in its agenix file. Revoke it on the same Applications page
with **Delete**.

### Replace a token

Create an independently scoped replacement before revoking the old token during routine rotation. Update only the
relevant agenix file and deploy it to the sites host. The service reads the file when a deployment needs a
collaborator lookup, so no service restart is necessary.

Make a repository deployment and confirm that its collaborators can reach its private `main` site or preview. Only
then revoke the old token at the forge. If the current token may be exposed, revoke it immediately and install the
replacement afterwards; existing stored access lists continue to authorize visits, but a deployment that needs a new
collaborator lookup cannot complete until a valid token is installed.

## Upgrade the sites PostgreSQL major version

Use the manual `pg_upgrade` procedure in
[the database runbook](../postgresql/README.md#upgrading-postgresqls-major-version), with the sites-specific handling
below. NixOS has no major-upgrade option or unit. Changing the package and switching is not a migration: if the new
default data directory has no `PG_VERSION`, the module initializes an empty cluster there.

The sites cluster has its own package pin and uses the channel's newest major rather than a host cluster's
application-compatible major. Its package and data directory are selected in `default.nix`. The host runbook's
application compatibility constraint, registered nightly database dumps, off-site backup checks and personal
TLS-login checks do not apply here.

Perform the migration by hand inside the sites container, with site downtime planned:

1. Select the old and new packages and data directories before changing the package pin. Initialize the new cluster
   with `initdb` flags compatible with the old cluster, and do not start it.
2. Stop both clusters as directed by the shared procedure. Run the **new** `pg_upgrade`, first with `--check` and
   then for the migration, supplying both binary directories, both data directories and a private socket directory.
3. Use copy mode. Do not add `--link` or `--swap`: these databases have no backup, and the untouched old cluster is
   the only local fallback if the migration is rejected.
4. Start the new cluster and run every SQL script generated by `pg_upgrade` as `postgres`. Regenerate statistics with
   `vacuumdb --all --analyze-in-stages --missing-stats-only`, followed by `vacuumdb --all --analyze-only`.
5. Verify PostgreSQL, `site list`, every active site's launch and `site db` reads against databases known to contain
   data. Start a sleeping site and verify an image site as well. Confirm that pushed and kept files are still present
   and that private, public and repository-collaborator access behave as registered.
6. Only after accepting the verified migration, remove the old cluster with the deletion script whose path
   `pg_upgrade` prints on completion. Until then, retain it: there is no nightly dump or backup from which to recover
   a deleted old cluster.

Site databases and logins continue to be created and dropped by the sites service after the upgrade. Do not register
them with the host database module or add them to the nightly backup.
