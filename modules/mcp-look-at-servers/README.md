# Looking at the servers

`mcp-look-at-servers` gives a box's agents two tools. It is on by default. The login behind it is
[agent-readonly-ssh](../agent-readonly-ssh/README.md), which every machine with the `server` profile has.

- `look` runs a command and returns what it printed. Nobody is asked, because nothing can be changed: `run LINE` takes any
  shell line, but can neither write nor use the network.
- `run_as_root` posts one shell line in its person's notices room and runs it as root once they approve it there. It works
  on a server that runs the [approval service](../matrix-approval/README.md) with a channel for that person, and only for a
  fleet's admins. After two minutes without an answer it returns the request's ID, and `look` with `wait ID` picks the result up.
  On a server the fleet doesn't run nobody is asked: the line runs at once with `sudo -n`, which works only if the login
  there may use sudo without a password.

## The servers

Every machine in `fleet.publicAddresses` is there by itself. Others are added to `homelab.agentServers` in the box's module:

```nix
homelab.agentServers.NAME = {
  address = "ADDRESS";
  proxy = "127.0.0.1:PORT"; # a tunnel's end on the box, where the server has no way in of its own
};
```

A server the fleet doesn't run has no read-only shell: say `readonlyShell = false`, and whoever runs it makes an ordinary account
named `PERSON-agents` there, with the person's agent key in its `authorized_keys`. An agent can run any command
there, with that account's rights and no more: give it sudo only if agents may be root on that server without asking. Without a `hostKey` the first key the server shows is remembered in the box's
`~/.ssh/known_hosts`.

## A box's key

The key is `~/.ssh/agents_ed25519` on the box, without a passphrase, since agents work while its person is away. Without it
the tool says so.

```sh
ssh-keygen -t ed25519 -N "" -C "PERSON's agents" -f ~/.ssh/agents_ed25519
```

The public half goes into `fleet.people.PERSON.agentsKey`, and to every server the fleet doesn't run. Rotating and revoking it is
[described with the login](../agent-readonly-ssh/README.md#rotate-a-key).
