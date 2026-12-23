# ADR-0018: a hosted site is reached only through its own sockets

status: accepted
date: 2026-12-23

## Context

One box serves many people's websites, public and private, written by agents. Any of them may have a bug that lets
a stranger run code as that site. Sites on one machine share its loopback and its file system unless something stops
them.

## Decision

- Each site runs as its own user and serves only on Unix sockets in a folder that it and the front proxy can open. It
  may not bind a network port; it may connect out.
- A request is the site's agent's only when it came on the site's agent socket, which only the box's login opens. Coming
  from the same machine proves nothing.
- A site's files are readable by its user alone, and its service runs sandboxed, writing only to its own folders.

## Consequences

- A site taken over by a stranger reaches no other site, past the sign-in or around it, and reads no other site's files.
- A site needs no token or secret of its own to know its agent.
- A program that can only listen on a TCP port needs a small socket adapter in front of it, or an image that brings one.
- On a developer's machine the same site still serves on a local port; only the hosted launch passes the sockets.

## Rejected options

- **A network namespace or container per site.** The same walls, but each site then needs its own virtual network to
  reach out, and waking a sleeping site takes longer.
- **A token per site for its agent.** One more secret per site to store, rotate and leak, where the socket's owner
  already shows who connects.
- **Trusting loopback.** Every process on the machine is then the agent, every site included.
