# ADR-0023: agents don't hold people's keys

status: accepted
date: 2026-12-23

## Context

Agents work on the servers' configuration and need to see the servers. They also read web pages, mail and transcripts, any of which
can carry instructions, so a devbox may be controlled by a stranger.

## Decision

- An agent logs into a server as a user of its own, without sudo, and can read logs, units and hardware state.
- Anything that changes a server is one named command, sent to that person's chat account, and runs only after their approval
  there. No answer means no.
- Agents are never recipients of a host's secrets, and no devbox holds a fleet key, its passphrase or a sudo password.
- Approval has one implementation, which every command that needs it uses.

## Consequences

- A controlled devbox can read a server's state and ask. It can't act.
- A change waits until its person has answered.

## Rejected options

- **A person's key with a passphrase on the devbox.** Agents act at once, but whoever controls the box can wait for the passphrase.
- **Approval in the session's terminal.** It is where the person works, but whoever controls the box can type there too.
