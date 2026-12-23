# ADR-0016: a service's name doesn't say where it runs

status: accepted
date: 2026-12-23

## Context

Passkeys, OAuth redirects, clone URLs and clients' settings hold a service's name. Agents publish pages that nobody has read.

## Decision

- Every service is `<name>.<domain>`, with the one domain of `fleet.nix`. A host's own domain is never part of a service's name.
- What runs on several servers has the server's name in its own: `<name>-<host>.<domain>`.
- Agents' pages are under a second domain, with one wildcard certificate, and nothing else is under it.

## Consequences

- Moving a service changes only where its name points.
- A page can't set or read a service's cookie, and a browser treats its requests to a service as coming from another site.
- The wildcard certificate needs a DNS token.

## Rejected options

- **A domain for each server's services.** DNS needs no thought, but a move renames the service everywhere it is stored.
- **Agents' pages under the services' domain.** One domain to look after, but a page could set cookies that every service receives,
  and cookies marked `SameSite` would be sent with the requests it makes to them.
- **A certificate per page.** It needs no DNS token, but every new page requests one, and the certificate authority limits requests.
