# ADR-0015: nginx is the only door for the web

status: accepted
date: 2026-12-23

## Context

Most services answer over HTTP. Each brings its own idea of TLS, addresses and upload limits.

## Decision

- A web service listens on loopback, or on its container's address, and the proxy registry publishes it. One that needs more sets a virtual
  host itself.
- No web service opens a port in the firewall. A service that speaks another protocol opens its own port.
- Every virtual host has TLS and redirects plain HTTP, by default.

## Consequences

- Certificates, TLS settings, upload limits and logs are in one place.
- nginx is in front of everything, so its mistakes are too.

## Rejected options

- **Services answer on their own ports.** One program less in the path, but each then has its own TLS setup or none.
