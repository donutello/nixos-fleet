# boxq

`boxq` admits agent sessions across every project on one devbox. It accounts for the box's memory, fair sharing between
projects and the capacity of each model endpoint. It does not run tickets or agents: a runner offers work, receives a
grant, and releases the lease when that work ends. Read run progress from `agentq`, not from this queue.

Each box has one queue, running as its owner. Its socket and files are accessible only to that owner.

## Inspect the queue

```sh
boxq status
```

The JSON report contains:

| Field | What to look for |
|---|---|
| `config_error` | `null` means the last configuration reload succeeded. Otherwise the daemon is still using its last accepted configuration and this field explains the rejected edit. |
| `memory` | The cgroup's limit and current use, the configured reserve, the memory available for another admission, and any cgroup read error. An unavailable measurement closes admission rather than estimating free memory. |
| `offers` | Waiting workers, their projects and offered tasks. An `error` here, such as an unknown role, explains why an offer cannot be admitted. |
| `pools` | Each endpoint's active leases and configured maximum. A paid pool shows its current adaptive `cap` and `retry_until`. |
| `roles` | The currently accepted role-to-pool and role-to-model mapping. |
| `sessions` | Every lease, including a restored one that is temporarily disconnected. `project`, `worker`, `task`, `kind`, `role`, `pool` and `model` identify the work; `started`, `connected` and `peak_gb` describe its lease. |

Timestamps in the report and state files are Unix time in seconds. `active` includes disconnected restored leases: their
memory and endpoint capacity remain reserved while their worker is alive.

The daemon appends grants, releases and paid-rate-limit reports to:

```text
~/.local/state/boxq/events.jsonl
```

A release records whether the client released it, the connection dropped, or the worker process exited. This is queue
usage history, not a record of ticket completion or first-try success; those belong to the runner.

## Change the queue policy

The owner edits:

```text
~/.config/boxq/queue.toml
~/.config/boxq/roles.toml
```

The install unit creates either file from the module's defaults only when it is missing. Later switches and restarts do
not replace owner edits. The daemon notices changes while running; do not restart it to apply them. After an edit, run
`boxq status` and check `config_error`. A parse or validation error leaves the previous accepted configuration in
force; correcting either file triggers another reload. An invalid configuration at initial startup prevents the daemon
from starting.

### Priorities and project weights

`levels` lists the permitted priority levels from most urgent to least urgent. A task's `level` must occur in this list.

Under `[projects]`, each entry has a positive `weight`:

```toml
[projects.project-name]
weight = 2
```

The table key must exactly equal the `project` slug sent by the worker. An unlisted project has weight 1. Among
admissible tasks at the same priority, the queue chooses the project with the fewest active leases divided by its
weight, then the oldest queued task. Weights therefore share capacity only when projects are competing; they neither
cap a project nor reserve unused capacity for one.

The daemon does not derive project names. Name a project after its workspace's kebab-case folder so that its weight
entry and status output are recognizable. `worker` is another kebab-case slug chosen by the runner and must be unique
among connected workers. Task IDs are opaque printable strings, unique within a worker's active leases. A task's `kind`
should stably describe sessions with similar memory use, because memory history is learned per project, pool and kind;
it defaults to `session`.

### Memory admission

The `[memory]` settings are:

| Setting | Effect |
|---|---|
| `reserve_gb` | Memory kept unavailable to agent admissions for the owner and the box's ordinary services. |
| `default_gb` | The admission estimate until enough observations exist for that project, pool and task kind. |
| `history` | How many recent observations feed an established estimate. |

The daemon measures the worker's whole process tree, including anonymous and shared-memory resident pages. After three
recorded observations, it uses the largest of the retained recent peaks. The lease's estimate remains reserved until the
daemon has observed the running process tree. Current use is the box cgroup's `memory.current` less the file cache the
kernel can give back, not the model host's or physical machine's free memory.

A worker must send the PID whose descendants run its sessions. Reusing a PID does not restore an old lease: the daemon
also records the process's start time.

### Model pools

Each `[pools.NAME]` entry in `queue.toml` defines one endpoint. Every pool has:

- `kind = "local"` or `kind = "paid"`;
- `api_base`, the OpenAI-compatible API base handed to runners;
- `max`, the largest number of concurrent boxq leases for that endpoint;
- optionally `token`, a path to a bearer-token file, never the token itself.

`api_base` is passed to the runner unchanged. For the main OpenAI-compatible gateway it includes its `/v1` suffix and
has no trailing slash.

A local pool has nothing more. Whose request the model answers next is settled
[in front of the model](../vllm-main-model/README.md#who-gets-a-place), across both boxes, so a session may start here and
then wait there. The roles therefore call the model `main-model-worker`, which never takes a person's own place.

A paid pool's admission cap starts at `max`, shrinks after reported HTTP 429 responses, and observes
any reported retry delay.

### Role mappings

Each top-level table in `roles.toml` maps one role to a pool and the model identifier that pool expects:

```toml
[writer]
pool = "local"
model = "model-name-from-the-endpoint"
```

The initial mapping provides `writer`, `checker` and `cheap-reader`. An offered task names a role, not a model. An
unknown role is reported on the offer and is not admitted. Changes to this file affect new grants; they do not rewrite
a running session's lease or reconfigure its agent.

## Endpoint credentials

The local pool's token path normally refers to the owner's shared `llm-<person>` gateway credential. That one-line
credential authorizes model calls. The grant
contains `api_base`, `model`, `pool` and `token_path`; it does not copy the token into the grant.

Issue, rotate and revoke the credential with
[the web gateway's token procedure](../nginx-edge/README.md). Each credential is independent; there is no
administrative master token. The secret's whole contents are the opaque token. Never place its value in either TOML
file.

For rotation:

1. Mint an independent replacement and put it in the credential's agenix file using the fleet's secrets procedure.
2. Deploy the change to every gateway that accepts the credential. Restart each gateway's authenticator and reload
   nginx as the gateway procedure requires; the old value is revoked only after every accepting gateway has done so.
3. Let the updated secret reach the box. boxq needs no restart.
4. Restart running agent sessions unless their runner explicitly documents reading `token_path` on every request. A
   session-start reader otherwise keeps the revoked value in memory. Restarting the box through its normal restart
   mechanism also restarts those consumers, but interrupts their work.

For permanent revocation without a replacement for the holder, use the gateway procedure's undisclosed random
replacement and deploy it everywhere. An authentication failure is not a rate limit and must not be reported with
`boxq rate-limit`.

## Report a paid endpoint's rate limit

A runner must distinguish an actual HTTP 429 from connection, authentication and other API failures. For a 429 it
reports the paid pool, with the route's retry delay in seconds when one is known:

```sh
boxq rate-limit POOL --retry-after SECONDS
```

Without `--retry-after`, the delay is zero. Each report halves that pool's admission cap, down to one, and persists the
cap and retry deadline. The report does not contact the provider. The same command is available to an operator
investigating a provider's rate limit, but should not be used to guess at one.

A reduced cap grows back by one place after each quarter of an hour without another report. To reset all learned
paid-pool backoff after confirming that the recorded state is wrong, stop the service, remove only its paid state, and
start it again:

```sh
sudo systemctl stop boxq
rm ~/.local/state/boxq/paid.json
sudo systemctl start boxq
```

This drops every queue connection. Every session that is still running must then reconnect with `hold` as described
below.

## Reconnect and recover

A normal worker sends `hello`, offers tasks with `want`, and ends an admitted lease with `release`, optionally including
its observed `peak_gb`. An empty offer withdraws waiting work. A wait timeout returning no grant does not by itself
release or cancel work; the worker must withdraw its offer or keep waiting according to its own lifecycle.

### After the boxq service restarts

The service starts at boot and restarts automatically if it exits. It saves leases in `leases.json` and restores only
those whose worker PID and process start time still match. A restored lease initially has `connected = false`.

A runner whose session is still running must reconnect with the same `project` and `worker`, then call `hold` with the
same task ID, role and kind. `hold` reattaches the lease without another capacity check and returns the grant again.
It can recreate a missing lease, so it is only for work that is already running, never a way to bypass admission for
new work.

If `boxq status` continues to show a disconnected lease:

- Resume or reconnect its runner with the same worker and task identity.
- If the worker process has exited, the daemon releases the restored lease during its process survey; no manual lease
  deletion is needed.
- If the process is alive but the session has been abandoned, stop that worker process so the daemon can account for
  its exit.

There is no standalone lease-release CLI. Restarting boxq again does not clear a live worker's lease, because the same
process identity restores it again.

### After the whole box restarts

Running agent processes do not survive a box restart, and `/tmp` is empty. Old leases therefore fail the process
identity check and are discarded. The owner-editable policy and the queue's local state remain on the box's home
filesystem.

Resume an interrupted session from its saved t3code thread. For queued ticket work, use `agentq` to resume from the
workspace's tickets, branches, worktrees and notes rather than assuming an interrupted turn completed. Do not call
`hold` for a process that no longer exists; new work goes through ordinary admission. A model reply that broke off
midway is the runner's retry responsibility, not a new queue policy decision.

## State and backup

The devbox is not backed up, and boxq adds no backup of its own.

| Path | Contents | After a restart or loss |
|---|---|---|
| `~/.config/boxq/queue.toml` | Owner policy: levels, memory, project weights and endpoint pools | Survives a restart. Recreate the owner's choices after losing the box. |
| `~/.config/boxq/roles.toml` | Owner role-to-model mappings | Survives a restart. Recreate the owner's choices after losing the box. |
| `~/.local/state/boxq/leases.json` | Admission and process identities for running sessions | Restored only while the same worker processes exist. |
| `~/.local/state/boxq/estimates.json` | Learned memory-use history | Rebuilt by subsequent sessions; early admissions use the default estimate again. |
| `~/.local/state/boxq/paid.json` | Learned paid-pool caps and retry deadlines | Rebuilt from later endpoint responses; a lost file starts each cap at its configured maximum. |
| `~/.local/state/boxq/events.jsonl` | Local queue usage history | Rebuilt by later activity. |
| `~/.local/state/boxq/boxq.sock` | The owner-only daemon socket | Recreated by the service. |

In particular, memory estimates and event history are local, rebuildable usage state and are not backed up. Losing them
changes admission estimates and historical visibility, not the durability of a project's repositories or tickets.
