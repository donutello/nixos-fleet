# Model files

`homelab.modelFiles` downloads immutable Hub artifacts before the services that consume them. Consumers read a stable
`current` path; they do not download models, datasets, spaces or kernels themselves.

## Storage and publication

The default storage root is `/var/lib/model-files`. A host can override `homelab.modelFiles.directory`; substitute
that directory in the commands and paths below when it does.

Each artifact has:

- a content directory under `<artifact>/revisions/`, named by its full revision and a hash of its complete source
  declaration;
- a `<artifact>/current` symbolic link, replaced atomically only after a new download has passed verification;
- a source record at `.cache/model-files/source.json` inside the published revision.

Consumers use `homelab.modelFiles.artifacts.<name>.path`, which is the stable `current` path. Published files are
read-only. Changing `current` does not reopen files in an already-running consumer.

Downloads are staged under `.work` and serialized per artifact by a lock under `.locks`. A failed download or
verification does not replace the previously published revision. Old revisions are not pruned automatically. Before
removing one, stop or restart its consumers, confirm that `current` and no other needed configuration still refer to
it, and remove only that unreferenced revision directory.

The Nix store contains the fetcher, generated registry and unit definitions, never the artifact payloads. Consequently
the fleet binary cache does not acquire a second copy of these large files. They are also excluded from nightly
backups because their declared sources can create them again; restoration therefore depends on those sources still
serving the pinned revisions. See [ADR-0029](../../docs/decisions/ADR-0029-state.md) and
[ADR-0030](../../docs/decisions/ADR-0030-offline.md).

## Initial population

Declare every artifact with an immutable, full 40-character lowercase commit ID and list its consumer units in the
artifact's `consumers` option. Deploying the configuration creates one `model-files-prefetch@<artifact>.service`
instance per artifact. The prefetch target runs them before dependent consumers during startup.

A consumer is ordered after its prefetch and requires it. A failed prefetch therefore prevents a consumer that is
being started from starting, without preventing unrelated artifacts from being fetched.

To populate every declared artifact directly, run:

```console
sudo prefetch-model-files
```

With no artifact names, the command processes the whole registry in name order and stops at the first error. To use
the sandboxed systemd instance for one artifact instead, run:

```console
sudo systemctl start model-files-prefetch@<artifact>.service
```

Check the unit and the published path before starting a consumer manually:

```console
sudo systemctl status model-files-prefetch@<artifact>.service
readlink -f /var/lib/model-files/<artifact>/current
```

## Retrying a prefetch

Read the failure first:

```console
sudo journalctl -u model-files-prefetch@<artifact>.service
```

Correct the reported cause, such as connectivity, access to a gated repository, a missing declared file or an
upstream content mismatch. Then rerun the instance:

```console
sudo systemctl restart model-files-prefetch@<artifact>.service
```

`restart` reruns an active one-shot instance as well as starting a failed or inactive one. Staging and publication use
the same locks and verification as the initial fetch, so a retry cannot mix partial content into the published
revision.

## Updating an artifact

1. Review the upstream commit history and replace the artifact's `revision` with the selected full commit ID. Keep its
   `pinned:` comment current.
2. Deploy the configuration. The generated registry is a restart trigger for every active prefetch instance, and the
   switch also starts wanted instances that were failed or inactive. An unchanged artifact finds its recorded source
   already present and only republishes its existing revision; it does not download again. An instance deliberately
   detached from the prefetch target must be started explicitly.
3. After the changed artifact's prefetch succeeds, restart every unit listed in its `consumers` option. Publication
   does not restart consumers, and their stable `current` path does not make their unit files change.

If the new prefetch fails, the old `current` link remains intact. A consumer that is independently restarted while
its required new prefetch is failed can remain down; retry the fetch or restore the previous declaration.

A person may propose any pin update at any time. The weekly proposal is the reminder and normal update route, not the
only permitted one.

### Commit-history locations and report-only revisions

Each revision carries one ordinary `pinned:` comment, on its line or the line above, naming the repository's moving
default-branch history. With the default endpoint and the usual `main` branch, the locations are:

| `repoType` | Commit-history location |
|---|---|
| `dataset` | `https://huggingface.co/datasets/<repo>/commits/main` |
| `kernel` | `https://huggingface.co/kernels/<repo>/commits/main` |
| `model` | `https://huggingface.co/<repo>/commits/main` |
| `space` | `https://huggingface.co/spaces/<repo>/commits/main` |

Use the repository's actual moving default branch if it is not `main`. There is no separate report-only comment
syntax.

Ordinary revisions can be bumped by the weekly version proposal. The main model's weights
are report-only: a new revision is listed with the large download and any conversion work it needs, rather than
changed automatically. After reviewing that report, update the pin in a normal change, prefetch it successfully and
restart the consumers as above. The prefetch downloads the declared files; it does not perform a model conversion.

## Offline behaviour

A revision whose content directory and matching source record already exist needs no Hub request. This includes boot:
the prefetch checks the local record and republishes `current`, after which consumers can start without international
connectivity.

A missing artifact or a newly selected revision requires the configured endpoint. If it is unreachable, that prefetch
fails and its unpublished consumers wait for a successful retry. An old published revision does not satisfy a new
declaration. A published folder whose source record is missing or doesn't match fails the prefetch: it is never fetched
over. To run offline again, either restore connectivity and fetch the new pin or return the declaration to a revision
still present locally.

The default endpoint is `https://huggingface.co`. A host may configure a verified mirror, but a mirror also receives
any gated-download token sent through it. Hub telemetry and implicit ambient tokens are disabled; an ungated artifact
is fetched without authentication. Staging caches are not a second persistent artifact store.

## Gated-download token

Only artifacts marked `gated` need `homelab.modelFiles.tokenFile`. The file contains either a bare token or one
`HF_TOKEN` assignment, optionally written as an `export` assignment. Keep the value in agenix, never in Nix, a command
line or an unencrypted file.

A host fetching gated transcription artifacts declares its `transcribe-hf` secret from
`secrets + "/${config.networking.hostName}/transcribe-hf.age"` and sets:

```nix
homelab.modelFiles.tokenFile = config.age.secrets.transcribe-hf.path;
```

Its decrypted path is `/run/agenix/transcribe-hf`. A host with another gated use declares its own appropriately named
secret instead. The account behind the token must have accepted the terms of every gated repository it fetches.

### Issue

1. Sign in to the owning Hub account and accept each public gated repository's terms. A token does not bypass that
   step, and a read token cannot submit an access request.
2. Open <https://huggingface.co/settings/tokens/new> and create a fine-grained token. Scope it to the required
   repositories and select **Read access to contents of selected repos** (`repo.content.read`). Do not grant write
   access. **Read access to contents of all public gated repos you can access** (`canReadGatedRepos`) is a broader
   alternative, not an additional requirement for the selected repositories.
3. Edit the declared agenix file and store the new value as its bare contents or as one `HF_TOKEN` assignment. For the
   transcription secret, run from the fleet repository root, substituting the host's directory:

   ```console
   cd secrets
   agenix -e <host>/transcribe-hf.age
   ```

4. Deploy and perform a real gated download. A prefetch whose revision is already fully populated validates only its
   local source record and therefore does not test whether the Hub accepts the token.

### Rotate

Routine rotation uses two independently created tokens so the old one can remain working until the replacement has
been tested:

1. Create a separate replacement token with the same minimal repository scope, leaving the old token working.
2. Put the replacement in the agenix file and deploy it.
3. Verify a fetch that actually downloads gated content, such as an intentional pin update or initial population on a
   machine without that revision. If no such fetch is pending, keep the old credential until the replacement has been
   verified; already-published artifacts need neither credential.
4. Open <https://huggingface.co/settings/tokens>, choose **Manage** for the old token and delete it.

The Hub's **refresh** operation replaces a token's value and is a revocation action, not a way to overlap old and new
credentials. Use a separately created token for routine rotation.

If a token leaks, delete or refresh it immediately from **Manage**, then deploy a replacement. Local published
artifacts remain usable, but missing or newly pinned gated artifacts cannot be fetched until a valid replacement is
deployed.

### Revoke

When continued fetching is required, deploy a replacement or remove the dependent gated declarations first. Then
delete the token from **Manage** on the Access Tokens page. Revocation does not alter artifacts already on disk; it
only prevents future authenticated downloads. Remove the agenix entry only after no configuration references it.

## Restoration

Artifact directories are not restored from a backup or copied out of the fleet cache. Restore the host configuration
and its agenix secrets, then fetch the same declared pins again:

1. Deploy the model-files configuration without expecting artifact data to appear from another backup set.
2. Restore access to the configured endpoint. For gated artifacts, deploy a valid token and confirm that its account
   still has access to the repositories.
3. Populate all declared artifacts:

   ```console
   sudo prefetch-model-files
   ```

   If one artifact fails, correct the error and rerun the command; artifacts after the failure are not attempted in
   that run. Individual prefetch units can instead be restarted one at a time.
4. Confirm that each `current` link resolves to the intended revision, then restart the consumers that were waiting
   for or already using the artifacts.

Once every required revision has been downloaded and published, normal startup and operation are offline again. If an
upstream no longer serves a required revision and no local copy survives, the fleet cannot reconstruct that artifact
from its backups or binary cache; a source still carrying that exact revision is required.
