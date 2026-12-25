# ADR-0023: agents don't hold people's keys

status: accepted
date: 2026-12-23

## Context

Agents work on the servers' configuration and need to see the servers. They also read web pages, mail and transcripts, any of which
can carry instructions, so a devbox may be controlled by a stranger. On the box itself the large models' agents run without walls:
they seldom go badly wrong, and a wall that stops work costs their person more than it saves.

## Decision

- An agent logs into a server as a user of its own, without sudo. It may run any command there where nothing can be written and
  nothing reached over the network, and nobody is asked.
- Anything that changes a server is sent to that person's chat account and runs only after their approval there: a named command,
  or, for an admin's agents, one shell line as root, shown whole. No answer means no.
- Agents are never recipients of a host's secrets, and no devbox holds a fleet key, its passphrase or a sudo password.
- Approval has one implementation, which every command that needs it uses.

## Consequences

- A controlled devbox can read what every user of a server may read, and ask. It can't act.
- The boundary is between the box and the servers, not around the agent. What a person's session brings into the box, such as a
  forwarded SSH agent, is in the agents' hands too.
- Whoever approves a root line has to read it: nothing else stands between it and the server.
- A change waits until its person has answered.

## Rejected options

- **Only named commands.** Each is narrow, but work on a server needs a new one every time, and until it is deployed the person types
  the line themselves.
- **A person's key with a passphrase on the devbox.** Agents act at once, but whoever controls the box can wait for the passphrase.
- **A way to run without asking, for a box or for some hours.** A controlled box waits for it, then has the server.
- **Approval in the session's terminal.** It is where the person works, but whoever controls the box can type there too.
