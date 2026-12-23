# Configuration builds

The importing host builds every machine of the fleet from the configuration's `main`, so that the machines download
their systems from its store (see [the cache](../harmonia-cache/README.md)) instead of building them.

| Unit | When | What it does |
|---|---|---|
| `config-builds` | every five minutes | when `main` has moved, runs the checks and builds every machine |
| `config-lock` | 01:00 | moves `flake.lock`, runs the checks, builds every machine, then pushes the new lock to `main` |

These are plain services that read `main` and nothing else, not a runner of the forge: a pull request can change a
workflow, but it can't change what runs beside the key that writes to `main`.

- **Nothing is pushed unless every machine built.** A failure leaves `main` on the last lock that built.
- **A commit that failed isn't built again** until `main` moves or the nightly run gets past it. The unit keeps failing, so
  its alert stands.
- **Something merged during the nightly run** makes it start over once from the new `main`.
- Each machine's last complete system stays linked under `/var/lib/config-builds/systems`, so the cache keeps it.

## The keys

`fleet.configRepository` holds the repository's address and the SSH host key of the machine it is on. Each key is a pair
of its own, made with `ssh-keygen -t ed25519 -N ''`: the private half is the secret, the public half a **deploy key** in
the forge, under the repository's **Settings → Deploy keys**.

| Secret | Deploy key |
|---|---|
| `<host>/config-write-key.age`, on this host | with write access |
| `<host>/config-read-key.age`, on every server | read-only |

The server profile uses the read key for the nightly update and for `nixos-rebuild` run as root. A private repository
that the configuration takes as an input gets the same public keys, all read-only.

To replace a key, add the new deploy key, change the secret, switch the host, then delete the old deploy key.

## Protecting main

In the repository's **Settings → Branches**, protect `main`:

- pushing only for listed users, with no user listed, and **deploy keys with write access** allowed;
- merging only for the admins;
- no force pushes.

The upkeep account and the people's agents may write to other branches, and neither push nor merge into `main`.

## When it fails

```sh
journalctl -u config-builds -u config-lock
sudo systemctl start config-lock
```

A failed commit is fixed by the next one on `main`, not by a push from this host. To build the same commit again, for
instance after the cache was unreachable, start `config-lock`.

Nothing here is backed up: the checkout and the links are made again by the next run.
