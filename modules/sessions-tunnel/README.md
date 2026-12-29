# sessions-tunnel

Keeps a workstation's t3code app connected to its person's devbox over the box's reverse tunnel, so it works away from
home without a VPN. The workstation profile imports it.

## Set up a laptop

Once, in the devbox:

```sh
sessions-connect laptop
```

Each machine needs this once, after it has been updated to a configuration that has this module. Run the line it prints on the laptop, then paste its link into the t3code app. From then on the tunnel starts at login
and reconnects by itself; there is nothing to do again.

The login account's name must be the person's name in the fleet: it picks the endpoint, `tunnel-<name>`.

## Check and repair

```sh
systemctl --user status sessions-tunnel
journalctl --user -u sessions-tunnel -e
```

The app reaches the box at `http://127.0.0.1:13773`. To cut a lost laptop off, remove the `laptop:` entry from the box's
`~/.config/chisel-server/users.json`, set up the remaining laptops again, and revoke the lost one's session
(`t3 auth session list`, `t3 auth session revoke`).
