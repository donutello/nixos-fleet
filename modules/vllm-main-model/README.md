# Main model

The main model is a two-card vLLM service on the host that imports this module. It listens only on
`127.0.0.1:8012`; remote clients, including chat applications, reach it through that host's AI gateway. The gateway
authenticates its own bearer tokens. The model server has **no accounts, passwords, API keys or Hub token of its
own**, and must not be exposed directly or added to the firewall. Gateway-token administration is in the
[web README](../nginx-edge/README.md).

## Who gets a place

The model answers eight requests at once. A place is held for one request, not for a whole session. `places.py`, between nginx
and the gateway, keeps the line; whoever finds no place waits, and isn't refused.

| Places | Whose | Name to call the model by |
|---|---|---|
| one each | the people in `homelab.mainModel.places.people`, for their own sessions | the model's own, `fleet.inference.main.model` |
| `shared` | first a person's further sessions, and callers who are not in that list | the model's own |
| | with them, what runs on a person's token without that person waiting, such as a chat watch | `main-model-guest` |
| | then the queues' workers | `main-model-worker` |
| `helpers` | notes, reading web pages and passages | `main-model-helper` |

A person's own place is never lent. The shared ones are split evenly while more than one person has something waiting, and
all go to one while the others have nothing. The same names give vLLM's priority, which decides who keeps the model's memory
when it runs short. All names reach the same model. To see who waits, count the connections:

```sh
ss -tn state established '( sport = :8013 )'
```

The container runs with Hub telemetry, usage statistics and implicit Hub authentication disabled. Its network access
is restricted to loopback. It does not fetch pictures or other media from URLs in requests; pictures supplied inline
in the request still work. A normal start downloads nothing.

## Inspect or restart the service

The model unit is `podman-flash-next.service`; the GPU module's card-presence gating targets that unit name.

```sh
systemctl status podman-flash-next.service main-model-report.service
journalctl -u podman-flash-next.service -u main-model-report.service -n 100 --no-pager
```

Restart only the model with:

```sh
systemctl restart podman-flash-next.service
```

The pre-start P2P check must copy its test pattern correctly in both directions and pass NCCL all-reduce. A failed
check prevents the model from starting. The `postStart` hook then starts `main-model-report.service`, which waits for
one answer and runs the long-prompt concurrency test. It writes the latest events and summary to:

```text
/var/lib/main-model/results/post-start.json
```

It also posts the summary to the alerts room. Inspect a completed run with:

```sh
systemctl status main-model-report.service
python3 -m json.tool /var/lib/main-model/results/post-start.json
```

To repeat the full check deliberately, run:

```sh
systemctl restart main-model-report.service
```

This is a real, sustained model load, not a lightweight health probe. Its answer check and stall test do **not**
constitute an answer-quality evaluation.

## Provide the local image

The container uses `localhost/main-model:1a001d58-cu129-torchcodec-cpu` with `pull = "never"`. The repository does
not build or import that tag automatically. Build it into **rootful** Podman on the model host before the first model
start and whenever its image storage has been lost. Podman never pulls a missing image at service start; the unit
fails instead.

The upstream nightly tag is:

```text
docker.io/vllm/vllm-openai:cu129-nightly-1a001d584244bd21829a5e5bd4a376ea141c0ce3
```

Pull it by its immutable digest, then add only the CPU torchcodec replacement:

```sh
sudo podman pull \
  docker.io/vllm/vllm-openai@sha256:13f5a8d3bf9f7b3882bde9e4ed522c7a0f9d3865b46a8a2590fc0d7980f86f1b

workdir="$(mktemp -d)"
cat >"${workdir}/Containerfile" <<'EOF'
# pinned: https://hub.docker.com/r/vllm/vllm-openai/tags
FROM docker.io/vllm/vllm-openai@sha256:13f5a8d3bf9f7b3882bde9e4ed522c7a0f9d3865b46a8a2590fc0d7980f86f1b
# pinned: https://download.pytorch.org/whl/cpu/torchcodec/
RUN pip install --no-deps --force-reinstall --no-cache-dir \
    "https://download.pytorch.org/whl/cpu/torchcodec-0.17.0%2Bcpu-cp312-cp312-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl#sha256=de8e58e5f30692ee7cf92b1b313d0ffdeaac95148525ef2a865067fca0255246"
EOF

sudo podman build --pull-never \
  --tag localhost/main-model:1a001d58-cu129-torchcodec-cpu \
  "${workdir}"
rm -rf "${workdir}"

sudo podman image inspect \
  localhost/main-model:1a001d58-cu129-torchcodec-cpu
```

The wheel's URL fragment makes pip verify its SHA-256. The CPU wheel replaces the CUDA-13 build that otherwise breaks
vLLM's import beside this image's CUDA-12.9 torch. It does not remove the model's ability to process supplied text
and pictures; this service does not decode video.

Rootful Podman uses `/var/lib/containers/storage`, with no repository override. Neither Podman's automatic pruning
nor another image-cleanup unit is enabled. Do not overwrite an older local tag when preparing an upgrade: a reverted
configuration needs that tag still to exist.

## Populate the checkpoint and drafter

The current configuration uses the default artifact root `/var/lib/model-files` and the default Hub endpoint. Both
artifacts are ungated and need no download token:

- `main-model-checkpoint`
- `main-model-drafter`

Fetch and publish both before starting the model:

```sh
sudo systemctl start model-files-prefetch@main-model-checkpoint.service
sudo systemctl start model-files-prefetch@main-model-drafter.service

readlink -f /var/lib/model-files/main-model-checkpoint/current
readlink -f /var/lib/model-files/main-model-drafter/current
```

If either prefetch fails, inspect its journal, correct the source or connectivity problem and restart that instance:

```sh
journalctl -u model-files-prefetch@main-model-checkpoint.service -n 100 --no-pager
systemctl restart model-files-prefetch@main-model-checkpoint.service
```

Use the corresponding unit for the drafter. Publication is atomic: a failed new download leaves the previous
`current` revision intact. The model mounts both published directories read-only. See the
[model-files README](../model-files/README.md) for locking, verification, mirrors and detailed retry behaviour.

Once the image and both published revisions are present, start or restart the model:

```sh
systemctl restart podman-flash-next.service
```

## Upgrade the image or recipe

Treat the base image, its vLLM revision, the recipe and the torchcodec layer as one compatibility set.

1. Select the upstream nightly tag and record its immutable digest. Set `vllmRevision` to the **full vLLM commit ID
   embedded in that nightly tag**, not to an independently selected newer commit.
2. Pull and inspect that exact base. Confirm its Python ABI, torch version and torchcodec version. Select the CPU
   torchcodec wheel of the matching version and ABI, and pin its SHA-256. If no matching authentic CPU wheel exists,
   stop the upgrade rather than retaining a broken CUDA build or substituting an unpinned package.
3. Refresh the six original-file hashes in `default.nix` at the selected `vllmRevision`. Those originals must match
   the image's own files byte for byte, and every recipe patch must still apply. Update the recipe pin only as part of
   the same compatibility check.
4. Build a **new, uniquely tagged** local image using the procedure above, with the newly pinned base and wheel. Keep
   the previous tag. Update `image`, `vllmRevision`, the original-file hashes and this README's build inputs together.
5. From the fleet repository, run:

   ```sh
   nix fmt
   nix flake check
   read -rp 'Fleet host configuration name: ' MODEL_HOST
   nix build ".#nixosConfigurations.${MODEL_HOST}.config.system.build.toplevel"
   unset MODEL_HOST
   ```

   The system build must successfully construct the overlay; evaluation alone does not prove that its downloads,
   hashes or patches work.
6. Put every change needed for that candidate in one reviewed commit, without unrelated version bumps. After it
   reaches `main`, the normal switch restarts the service on the new image. Confirm both the P2P pre-start check and
   `main-model-report.service` before treating the upgrade as good.

A `pinned:` proposal identifies versions to review; it does not establish that a new image and the existing patches
are compatible.

## Upgrade the checkpoint or drafter

The checkpoint and drafter revisions are **report-only**. A weekly proposal lists newer revisions and the required
large download or conversion work; it does not change either pin automatically. A person may still propose a reviewed
pin change at any time.

For a candidate revision:

1. Record baseline answers and timings on representative coding, JSON, prose and structured tasks, and retain the
   current post-start benchmark summary.
2. Review the candidate checkpoint and any required conversion. The prefetcher downloads declared files; it does not
   perform a conversion. Produce and pin any converted artifact before configuring the service to use it.
3. Update the selected full revision in a normal change. Deploy the artifact declaration and run its prefetch
   explicitly if the switch-time restart does not cover an inactive or failed instance.
4. Confirm that the new `current` link resolves successfully before restarting the model. Then require the P2P check,
   one-answer check and concurrency test to pass.
5. Compare representative answers and timings with the baseline before keeping the candidate. A successful download
   or one syntactically valid answer is not quality validation. There is currently no separate automated
   answer-quality harness.

There is no documented upstream rule requiring the DFlash2 drafter revision to move in lockstep with every checkpoint
revision. The drafter is coupled to the target architecture and to the serving patches, rather than to each target
commit. Do not bump it merely because the checkpoint moved. Conversely, do not assume that an unchanged drafter fits
a different architecture. Validate each selected pair together; reduced speculative acceptance or a performance
regression is a reason to investigate the pairing, not something to conceal by changing both pins blindly.

## Roll back one candidate

Revert the single commit that introduced the candidate and merge that revert through the normal `main` process. Do
not pin a server, edit a local container tag or move a `current` symlink by hand.

The revert restores the matching image tag, recipe, revision and artifact declarations together. Podman does not
prune the old image automatically, and model-files does not prune old published revisions automatically. With those
local copies retained, the rollback's prefetch can republish the old artifact and the model can restart without a
large download. Confirm the rollback with `main-model-report.service`.

Retain the previous image tag and artifact revisions for as long as they are needed for rollback. If either has been
removed manually, rollback requires fetching that exact pinned source again; no newer tag or revision is an automatic
substitute.

## The looped adapter is not enabled

The proposed adapter is `alesha-pro/Looped-Qwen3.8-Flash-Next`, with `ckpt_final.safetensors` and
`ckpt_final.json`. Its upstream card describes runtime depths 1, 2 and 3, selected by `VLLM_LOOPED_NUM_PASSES`, but
its example installs a plugin from alesha-pro's Strata fork and targets the official FP8 checkpoint on an H200.

That is **not a supported configuration of the pinned two-card recipe or of the current image**. The module declares
no adapter artifact, plugin pin, loop count or architecture override. Adding the card's environment variables alone
would not make the trial supported.

A trial therefore requires a separate reviewed implementation with immutable adapter and plugin pins. Before it can
replace the plain model, it must:

1. load beside the existing recipe patches and the unchanged fleet checkpoint across both cards;
2. be compared with a baseline of the plain model on the same representative tasks;
3. produce better answers in no longer time in those runs; and
4. pass the P2P, answer and concurrency checks.

If those conditions are not met, leave it disabled and record the reason in the trial's report. No successful trial,
depth choice or fallback decision is claimed here.

## First-run acceptance on new hardware or a new stack

Treat first-run measurements as work to perform, not as results already obtained:

- Confirm that both cards are visible and that the P2P pre-start check passes.
- Inspect actual host-memory use, card-memory use and the cache capacity reported by the running server.
- Run the post-start answer and concurrency checks and save their actual output.
- Measure the power limit before considering any clock change. The recipe's HBM clock setting and core overclock are
  not enabled by this module; any such experiment requires the fleet owner's explicit approval and separate
  measurements.
- Do not copy an earlier throughput, first-token latency or cache-pool measurement into the new run's report.

The current configuration uses the measured per-process pinned host-memory table copies.
`homelab.mainModel.sharedPinnedTable` defaults to `false`, and an assertion rejects enabling it because no
cross-process table loader is implemented. Do not describe sharing as available, and do not move the table into card
memory as a fallback: that is a different, rejected capacity trade-off.

## Backup and loss

| Item | Location | Nightly backup | Recovery |
|---|---|---|---|
| Checkpoint and drafter | `/var/lib/model-files/main-model-{checkpoint,drafter}` | No | Fetch the declared immutable revisions again. |
| Base and layered OCI images | Rootful Podman's `/var/lib/containers/storage` | No | Pull the pinned base and rebuild the local layer. |
| vLLM's runtime cache | `/var/cache/main-model` | No | Let the service recreate it. |
| Benchmark events and latest summary | `/var/lib/main-model/results` | No | Rerun `main-model-report.service`. |
| Model accounts, conversations or API keys | None in this service | Not applicable | Nothing model-specific to restore. |
| Gateway credentials | Their encrypted agenix files | Kept in the repository, not in model storage | Restore through the normal secrets procedure. |

The large artifacts and OCI images are also absent from the Nix store and fleet binary cache, so neither backup nor
cache recovery will recreate them. Chat-service databases and other application state belong to their own modules,
not to this model service.

After disk loss:

1. Restore the host configuration and its ordinary agenix secrets. Do not expect model data to arrive from a backup.
2. Restore access to the sources carrying the exact base-image digest, wheel and artifact revisions.
3. Rebuild the local image with the commands above.
4. Start both artifact prefetch instances and verify both `current` links.
5. Start `podman-flash-next.service` and require its P2P and post-start checks to pass.

If an upstream no longer serves a required revision and no local copy survives, the fleet cannot reconstruct that
exact model or image from its backups. Do not silently replace it with a newer revision. Conversely, once all pinned
inputs are present locally, startup and ordinary inference are offline again.
