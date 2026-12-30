# Project CI runners

A host that imports this module runs the `project-ci` NixOS container. It contains one user-scoped Forgejo runner for
each person (from `fleet.people`) with an entry in `homelab.projectCi.forgejo`, and one repository-scoped GitHub runner
for each configured project repository. Every job runs in Podman; neither kind of runner offers host execution.

The configuration repository's pull requests are checked here like any project's. What builds its `main` for the
machines is no runner at all, but the separate [configuration builds](../config-builds/README.md).

## Host settings and credentials

The importing host sets:

- `homelab.projectCi.hostAddress` and `homelab.projectCi.localAddress`: the two ends of the container's private IPv4
  veth.
- `homelab.projectCi.externalInterface`: the host interface used for the container's outbound NAT.
- `homelab.projectCi.cpuQuota` and `homelab.projectCi.memoryMax`: resource limits for the whole outer container.
- `homelab.projectCi.forgejo.<person>.uuid`: the UUID of that person's user-scoped Forgejo runner. A person
  has none until the forge runs and they have registered one.
- `homelab.projectCi.forgejoLabels`: the labels Forgejo workflows may select. Every label names an OCI image by
  digest with `:docker://`; host labels are not supported.
- `homelab.projectCi.github.<person>.<repository>.url`: one GitHub repository URL per repository-level runner. Person
  and repository attribute names are lowercase kebab-case, each person must occur in `fleet.people`, and each URL may
  be registered only once.

The secrets below live below the fleet's `secrets/` directory. `<host>` is the CI host's `networking.hostName`.

| Secret | Required plaintext |
|---|---|
| `<host>/project-ci-forgejo-<person>.age` | Only the token displayed for that person's Forgejo runner. The UUID belongs in the host configuration, not in this file. |
| `<host>/project-ci-github-<person>-<repository>.age` | Only the personal access token used to register that repository's GitHub runner. |

Declare each file in `secrets/secrets.nix` for the CI host and the admins. To edit one, run `agenix` from the fleet's
`secrets/` directory. For example:

```sh
read -rp 'CI host directory: ' CI_HOST
read -rp 'Person key: ' PERSON
agenix -e "${CI_HOST}/project-ci-forgejo-${PERSON}.age"
```

For a GitHub runner:

```sh
read -rp 'Repository key: ' REPOSITORY
agenix -e "${CI_HOST}/project-ci-github-${PERSON}-${REPOSITORY}.age"
```

Switch the CI host after changing configuration or secrets. The runner units run **inside** the container, so inspect
them through `nixos-container`; for example:

```sh
sudo nixos-container run project-ci -- systemctl list-units \
  'forgejo-runner-*' 'github-runner-*'
```

The decrypted credentials are mounted read-only into the outer container and are accessible to its root user only.
They are not mounted into job containers.

## Forgejo runners

### Register a person's runner

A user-scoped runner serves repositories owned by that user. Its UUID and token are a persistent credential pair, not
the deprecated one-time registration token. The token is displayed only when it is created or regenerated.

1. Sign in to Forgejo as the person and open **User settings → Actions → Runners**, at
   `/user/settings/actions/runners`.
2. Choose **Create new runner**, enter its name and description, and confirm. Copy the displayed UUID and token.
3. Set `homelab.projectCi.forgejo.<person>.uuid` to the UUID and put only the token in
   `<host>/project-ci-forgejo-<person>.age`.
4. Switch the CI host. Each person does this once the forge runs, so a new forge starts without runners.

The module constructs the Forgejo URL as `https://git.${fleet.domain}`. The daemon authenticates with the UUID and
token whenever it starts; it does not keep a local registration that must be restored.

To restart and inspect one person's runner, including after changing its token:

```sh
FORGEJO_UNIT="forgejo-runner-$(systemd-escape "forgejo-${PERSON}").service"
sudo nixos-container run project-ci -- systemctl restart "$FORGEJO_UNIT"
sudo nixos-container run project-ci -- systemctl status "$FORGEJO_UNIT"
```

If startup fails, read its journal:

```sh
sudo nixos-container run project-ci -- journalctl -b -u "$FORGEJO_UNIT"
```

### Add one of the person's repositories

No runner registration or secret change is needed. A user-scoped runner covers the person's current and future
repositories.

1. In the repository, open **Settings → Units → Overview** and enable the **Actions** unit.
2. Open **Settings → Actions → Runners** and confirm that the person's runner is available.
3. Set every workflow job's `runs-on` to a label in `homelab.projectCi.forgejoLabels`.

A workflow whose label does not match remains waiting for a suitable runner. Each label selects a digest-pinned image;
changing an image digest or label is a host-configuration change.

### Replace a Forgejo token

Rotation keeps the existing runner UUID:

1. Open the runner's **Edit** page under **User settings → Actions → Runners**.
2. Select **Regenerate token**, save, and copy the new token.
3. Replace the contents of `<host>/project-ci-forgejo-<person>.age` and switch the CI host.

A changed token file restarts the whole CI container during the switch, which ends the jobs that are running. No
work-directory cleanup is needed.

If a new runner is created instead, replace both its UUID and token and delete the superseded runner on Forgejo. A UUID
change also requires no local registration cleanup, but restarting the unit makes the cutover explicit.

A leftover `.runner` file from a deprecated registration setup conflicts with the declared UUID/token connection. If
the journal reports that conflict, remove only
`/var/lib/forgejo-runner/forgejo-<person>/.runner` **inside the container** and restart the unit. Do not remove the
rest of the directory for ordinary token rotation.

### Revoke a Forgejo runner

Delete the runner with its trash button under **User settings → Actions → Runners**. This is also the way to remove a
stale runner whose machine has been lost. Stop or remove the corresponding local configuration if it must not attempt
to reconnect.

The person's runner can be recreated with a new UUID and token when needed; no previous container state is required.

## GitHub runners

### Add and register a repository

Use a fine-grained personal access token restricted to the one project repository. Grant **Administration: Read and
write** on that repository; this is the permission used to create registration and removal tokens and to remove the
runner. A classic personal access token also works, but requires the broader `repo` scope, so prefer the fine-grained
kind.

1. Create the token in the repository owner's GitHub personal-access-token settings.
2. Add `homelab.projectCi.github.<person>.<repository>.url`, set to the complete
   `https://github.com/<owner>/<repository>` URL.
3. Put only the token in `<host>/project-ci-github-<person>-<repository>.age` and declare that file in
   `secrets/secrets.nix`.
4. For a public repository, apply the fork-approval policy below before enabling workflows.
5. Switch the CI host. The NixOS module exchanges the personal access token for a short-lived registration token and
   registers the runner as `github-<person>-<repository>`.

For a newly added runner, restart and inspect its unit if registration did not complete during the switch:

```sh
GITHUB_UNIT="github-runner-github-${PERSON}-${REPOSITORY}.service"
sudo nixos-container run project-ci -- systemctl restart "$GITHUB_UNIT"
sudo nixos-container run project-ci -- systemctl status "$GITHUB_UNIT"
```

Also confirm that the runner appears under the repository's **Settings → Actions → Runners**. Registration failures
are recorded in the same unit's journal.

After registration, the runner uses its own server-issued credentials. Expiry or revocation of the personal access
token does not revoke those credentials. A valid token is needed again when a changed token, URL or other
registration-relevant setting causes the NixOS module to register the runner afresh.

### Replace a GitHub token or re-register a runner

Replacing the age file makes the next service start perform a new registration. Remove the old GitHub registration
first so that a same-name runner does not conflict with it.

1. Stop the local unit:

   ```sh
   GITHUB_UNIT="github-runner-github-${PERSON}-${REPOSITORY}.service"
   sudo nixos-container run project-ci -- systemctl stop "$GITHUB_UNIT"
   ```

2. Open the repository's **Settings → Actions → Runners** and remove the existing runner. If its machine is
   unavailable, use **Force remove this runner**.
3. Mint a replacement personal access token with the same single-repository permission and replace the contents of
   `<host>/project-ci-github-<person>-<repository>.age`.
4. Switch the CI host, then start and inspect the unit:

   ```sh
   sudo nixos-container run project-ci -- systemctl start "$GITHUB_UNIT"
   sudo nixos-container run project-ci -- systemctl status "$GITHUB_UNIT"
   ```

An expired token left in the file cannot register the runner. Removing local files alone neither removes the GitHub
registration nor revokes its access.

### Revoke a GitHub runner

Removing or force-removing the runner under **Settings → Actions → Runners** is the runner-access revocation step.
Stop its local unit as well. For permanent removal, delete its `homelab.projectCi.github` entry and secret declaration
and switch the host so it cannot register again.

Revoke the personal access token separately when it is no longer needed. Token revocation alone leaves an already
registered runner able to receive jobs.

## Approve a fork's pull request on GitHub

For every public project repository, open **Settings → Actions → General**, find **Fork pull request workflows in
public repositories**, and under **Approval for running fork pull request workflows from contributors** choose
**Require approval for all external contributors**. Save the setting. Do not enable **Send write tokens to workflows
from pull requests**.

Approval is required before the proposed code runs on this infrastructure; it is not only a compute-quota control.
For each waiting pull request:

1. Open the pull request and select **Files changed**.
2. Review the proposed changes, especially anything below `.github/workflows/`.
3. If running that code is acceptable, open **Awaiting approval** in the upper-right corner.
4. Choose **Approve workflows to run**. A user with write access to the repository must do this.

A later push creates another workflow run. Review its new changes and check whether that run is waiting rather than
assuming an earlier approval reviewed the new commit. Runs awaiting approval for more than 30 days expire and are
marked failed.

An approved fork `pull_request` run receives no repository, environment or organization secrets. Its `GITHUB_TOKEN`
is read-only, normally limited to reading contents and packages. This differs sharply from `pull_request_target`:

- `pull_request_target` runs the trusted workflow from the base repository's default branch.
- It receives the base repository's token and repository and organization secrets.
- It runs regardless of the fork-approval policy.

Project checks and builds therefore belong on `pull_request`. Do not use `pull_request_target` to check out or execute
a fork's code on these runners.

## What a job can reach

### GitHub jobs

Every GitHub job must declare a job-level `container:`. A job without one fails during the runner's pre-job phase,
before any step executes. Defining only `services:` containers does not satisfy the requirement, and there is no host
execution fallback.

The runner's Docker-compatible entry point is guarded:

- Bind mounts are limited to sources below that repository runner's own work directory and to the immutable Nix
  store. The work directory is `/var/lib/project-ci-github/<person>-<repository>/work` inside the outer container.
- A job cannot mount another repository runner's work directory, the outer container's credential files, arbitrary
  host directories or the Podman control socket.
- Requests for additional capabilities, devices, GPUs, privileged mode, another runtime, security-option changes or
  volumes inherited from another container are refused.
- Host process, IPC, user, UTS and cgroup namespaces are refused, as are host networking and joining another
  container's network namespace.
- Temporary-file-system mounts are allowed.

Each job runs in a new Podman container, which is removed when the job ends.

### Forgejo jobs

Forgejo labels can select only the configured `docker://` images. Host execution and privileged containers are disabled.
Each job starts in a new Podman container with its checkout, its image's contents and two mounts from the host: the Nix
store, read-only, at `/host/nix/store`, and the Nix daemon's socket in `/host-daemon`. A workflow can ask for no mount
of any other source.

The mounts let a check reuse what the host already has:

```sh
nix flake check --store 'unix:///host-daemon/socket?root=/host'
```

So a job's builds can run in the host's daemon, as an untrusted user, **outside the CI container's `cpuQuota` and
`memoryMax`**. A job can read the whole store, and what it adds stays there until garbage collection.

### Shared limits and network access

The outer container has a private network and user namespace. `cpuQuota` and `memoryMax` limit all its runners, job
containers, image processes and caches together; they are not independent per-job allowances, and they don't cover
builds in the host's Nix daemon. The container shares
the host's kernel, so repository scoping and fork approval remain necessary even with these restrictions.

Outbound traffic is routed through the configured external interface with NAT. There is **no per-job network egress
allow-list**: a job can reach whatever the container's routes and the host firewall permit, including reachable
internal services. Filesystem isolation must not be mistaken for network isolation. Keep fleet credentials and
unauthenticated administrative services off every network path available to project CI.

The module supplies no fleet signing key, configuration-repository App key or service-state directory to a job. A
project repository's own CI secrets are different: when its forge makes them available to an event, the workflow and
its job can read them. Keep such credentials scoped to that repository's own deployment and never place fleet-wide
credentials in project CI secrets.

## State, backup and recovery

The CI container keeps no state worth including in the nightly backup.

| State | Disposition and recovery |
|---|---|
| Module configuration, runner UUIDs, image pins and encrypted secrets | Durable fleet configuration. Deploy them again after a loss. |
| Forgejo UUID/token pairs | Held by Forgejo and the encrypted secret files. A replacement runner can be created and its credentials replaced without restoring container state. |
| GitHub runner registrations | Reproducible. Remove stale GitHub registrations and register again with a valid personal access token. |
| GitHub and Forgejo work directories | Disposable checkouts and temporary job files. Fetch them again. |
| Forgejo action caches and runner workspaces | Disposable. They live below `/var/lib/forgejo-runner/forgejo-<person>` inside the container. |
| Podman images and container storage | Recreate them by running jobs. An image not already present must be pulled again at its configured digest. |
| Project build products and deployed sites | Managed by the project's own workflow and deployment target, not restored from this container. |

After losing the container or its storage:

1. Deploy the host configuration and encrypted runner credentials again.
2. Confirm that the Forgejo runner identities still exist; recreate any that were lost and rotate their tokens into
   the age files.
3. Remove stale GitHub runner entries and register each configured repository again.
4. Run a known project job for each forge and repository scope. This also repopulates required Podman images.

Do not restore old runner work directories as a shortcut. Registration, checkouts and caches can all be made again,
and an old GitHub registration is not revoked by restoring or deleting its local files.
