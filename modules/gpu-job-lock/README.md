# Compute-card lock

`gpu-run` coordinates cooperating consumers of a host's shared compute card. A picture or speech model holds the card
lock shared while it is loaded; a CUDA job first unloads those models and then takes the lock exclusively. The resident
search model remains on the card and takes no lock. The lock is cooperative, not a permission boundary: a process that
does not use it is neither blocked nor authorized by it.

## Running a job

```console
gpu-run <command> [argument ...]
```

The default lock file is `/run/gpu-queue/lock`; `homelab.gpuLock` configures it. Before requesting the exclusive lock,
`gpu-run` asks llama-swap to unload each configured picture and speech model through its per-model unload endpoint. It
does not use the global unload operation, which could also stop the resident search model.

An unload response need not prove that the model process has exited. The subsequent exclusive `flock` waits until every
shared holder has closed its lock descriptor, which happens when the model server exits. `gpu-run` then replaces itself
with the requested command using `flock --no-fork`, and that process holds the lock until it exits or passes the
descriptor to descendants.

A picture or speech request that arrives during a job starts its model server, which waits for a shared lock. llama-swap
waits for that server to become ready; its configured `healthCheckTimeout` determines when the waiting request fails.
The search model does not participate and remains available throughout.

## Model services

The llama-swap systemd environment marks its child processes. When those children invoke the configured `gpu` macro,
`gpu-run` therefore takes a shared hold rather than requesting an exclusive job lock. The front end itself is not
wrapped: doing so would hold the card even while no on-demand model was loaded.

The module identifies the resident search command's executable from its declarative llama-swap command and lets that
command run without the lock. Every other model command keeps its shared hold from before model initialization until
its server exits. The configuration assertion fails if the search command no longer has the expected macro-prefixed
form, rather than silently making the resident model a permanent shared lock holder.

A health check, warm-up or short-lived setup command is not a substitute for wrapping the resident server; the lock
would be released while the model was still using the card.

## Devbox jobs

A devbox receives `gpu-run` and a read-write bind mount of the directory containing the host's `homelab.gpuLock`. The
directory appears at the same path inside and outside the container, so box jobs and host model services open the same
lock file.

The same directory carries `control.sock`. On a host running llama-swap, `gpu-lock-control.service` listens there and
forwards only unload requests for the configured picture and speech model IDs to llama-swap's loopback HTTP API. It
forwards no inference, global-unload or pause operation. Boxes consequently need no network route or credentials for
the host's control API. A box without the socket skips unloading; on the llama-swap host, a configured but unavailable
control socket makes `gpu-run` fail instead of starting an uncoordinated job.

Users run CUDA jobs through `gpu-run` exactly as they would on the host. A box-private lock file or a different path
would not coordinate with the host's models.

Inspect the control path with:

```sh
systemctl status gpu-lock-control.service llama-swap.service
journalctl -u gpu-lock-control.service
```

## Exit, crashes and cleanup

The lock belongs to the kernel's open file description, not to the file's contents. Normal process exit closes its
descriptors; a fatal signal such as `SIGKILL` does the same. The lock is released when the last descriptor referring to
that open file description is closed.

Descriptors survive `fork` and `exec`. A child or daemon that inherits one can therefore keep the lock held after its
parent exits. Launchers should replace themselves with the model server, and unrelated background processes must not
accidentally retain the descriptor. If the lock remains held after a crash, find and stop the surviving server or child
process. There is no separate unlock operation or stale-lock state to clear.

Never delete and recreate the lock file as cleanup. Existing holders and waiters would still refer to the old file
while new callers opened a different one, so they would no longer share one exclusion lock.

A reboot needs no cleanup: every holder and waiter is gone, the kernel's locks disappear with it, and the runtime files
are recreated under `/run` at boot.

## State, backups and access

The lock has no persistent state. Its file holds no data, is not backed up and has nothing to restore. There are no
lock-specific accounts, passwords, tokens, keys or other credentials to issue, revoke or rotate.

The runtime file and control socket are root-owned but openable by system services and unprivileged box users so that
all cooperating consumers can coordinate. This shared access is not a GPU authorization mechanism; device permissions
remain separate.
