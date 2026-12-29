# sessions-tunnel

Keeps a workstation's t3code app connected to its person's devbox at `http://127.0.0.1:13773`, so it works away from
home without a VPN. The workstation profile imports it; the tunnel starts at login and reconnects by itself.

It is an SSH forward with the person's box key, `~/.ssh/devbox_<name>_ed25519`, to the port the fleet gives in
`people.<name>.boxSshPort`. A machine whose network lets no SSH out, behind a router that carries the box's SSH itself,
says where in `homelab.sessionsTunnel.via`. The login account's name must be the person's name in the fleet.

## Set up a machine

There is nothing to set up on the machine. To add it to the app, run `sessions-connect laptop` in the box and paste the
link it prints.

## Check and repair

```sh
systemctl --user status sessions-tunnel
journalctl --user -u sessions-tunnel -e
```

To cut a lost machine off, revoke its session in the box (`t3 auth session list`, `t3 auth session revoke`) and replace
the box key it held.
