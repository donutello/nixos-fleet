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

The model unit is `podman-main-model.service`; the GPU module's card-presence gating targets that unit name.

```sh
systemctl status podman-main-model.service main-model-report.service
journalctl -u podman-main-model.service -u main-model-report.service -n 100 --no-pager
```

Restart only the model with:

```sh
systemctl restart podman-main-model.service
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

The container uses `localhost/main-model:1ebed98-mc2-i` with `pull = "never"`. Nothing puts that tag there by itself: it has to be in
**rootful** Podman on the model host before the first start, and again whenever its image storage has been lost. Without it the unit fails.

### Keep a copy

The image can't be built again as it is: Docker Hub no longer has the nightly it starts from. Save it to a disk other than the one that holds
Podman's storage (about 27 GB), and do it again whenever the tag changes:

```sh
sudo podman save --output <other disk>/main-model-1ebed98-mc2-i.tar localhost/main-model:1ebed98-mc2-i
```

To bring it back:

```sh
sudo podman load --input <other disk>/main-model-1ebed98-mc2-i.tar
```

### Build it

This is how the image was made, and where to start from for a new one.

It is vLLM's nightly image of one commit with the files of
[ninjas28/Mistral5-vLLM-CMP170HX](https://github.com/ninjas28/Mistral5-vLLM-CMP170HX) copied over it, a port to these cards that replaces only
Python files. [`image/Containerfile`](image/Containerfile) says what else it needs and why.

```sh
workdir="$(mktemp -d)"
git clone https://github.com/ninjas28/Mistral5-vLLM-CMP170HX "${workdir}"
git -C "${workdir}" checkout 1ebed98d1d3bf22cc2bee9f9820ac64a937ddc2c
sudo podman build --tag localhost/main-model:1ebed98-mc2-i \
  --file "$(pwd)/modules/vllm-main-model/image/Containerfile" "${workdir}"
rm -rf "${workdir}"
```

The first start compiles kernels for the cards and takes several minutes longer; `/var/cache/main-model` keeps them for the next ones.

## Fetch the weights

They need no download token. The model's unit fetches them by itself when they are missing (63 GB); to do it ahead:

```sh
sudo systemctl start model-files-prefetch@main-model-checkpoint.service
readlink -f /var/lib/model-files/main-model-checkpoint/current
```

A failed download leaves the previous revision in place. See the [model-files README](../model-files/README.md).

## What callers have to know

- The model always thinks before it answers. `reasoning_effort` takes `low`, `high` or `max`; there is no "off", so a small `max_tokens` can end before
  the first word of the answer. Give short answers about 2,000 tokens more.
- `chat_template_kwargs` is refused with HTTP 400.

## Upstream

Plain vLLM can't replace the port yet. On 2027-01-02, none of the Mistral 5 kernels under
`vllm/models/mistral/mistral5/nvidia/` on vLLM's main branch named SM80 or Ampere, these cards' generation; those that
name a generation name SM90 and newer. This comes from reading the source: plain vLLM wasn't run on the cards. When it
gains SM80 kernels for this model, try the plain image of that commit first.

The `Containerfile`'s edit of `mtp.py` is [vLLM #75718](https://github.com/vllm-project/vllm/pull/75718), merged on
2026-12-22: drop it with the first image whose vLLM commit contains it.

## Upgrade

The nightly image, the port's commit and the weights belong together; change them in one commit.

1. Take the vLLM commit that the port's new version names, and the nightly image of that same commit.
2. Build the image under a **new** tag and keep the old one: going back needs it.
3. Before relying on it, let several long conversations run at once for half an hour and read the answers. The model before this one broke only with two or
   more requests at a time, never with one, and no start-up check showed it.
4. Require the P2P check and `main-model-report.service` to pass.

To go back, revert that commit. Neither Podman nor model-files deletes the old image or weights by itself.

## Backup and loss

| Item | Location | Nightly backup | Recovery |
|---|---|---|---|
| Weights | `/var/lib/model-files/main-model-checkpoint` | No | Fetched again. |
| Image | Rootful Podman's `/var/lib/containers/storage` | No | Build it again. |
| vLLM's runtime cache | `/var/cache/main-model` | No | Let the service recreate it. |
| Benchmark events and latest summary | `/var/lib/main-model/results` | No | Rerun `main-model-report.service`. |
| Model accounts, conversations or API keys | None in this service | Not applicable | Nothing model-specific to restore. |
| Gateway credentials | Their encrypted agenix files | Kept in the repository, not in model storage | Restore through the normal secrets procedure. |

After disk loss, restore the host's configuration and secrets, build the image, and start the model's unit; it fetches the weights.

If an upstream no longer serves a required revision and no local copy survives, the fleet cannot reconstruct that
exact model or image from its backups. Do not silently replace it with a newer revision. Conversely, once all pinned
inputs are present locally, startup and ordinary inference are offline again.
