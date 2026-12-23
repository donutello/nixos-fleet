# ADR-0019: one PostgreSQL per machine

status: accepted
date: 2026-12-23

## Context

Most services keep their data in a database, and each could bring its own server or file.

## Decision

- A machine whose services keep databases runs one PostgreSQL. Each service has its own database and login, reached over
  the machine's local socket, and its login reaches nothing else.
- A service that supports PostgreSQL uses it, rather than a file database of its own.
- Code the fleet doesn't review, such as what agents push, gets a PostgreSQL of its own, apart from the services'.
- Each database is dumped right before the backup that carries it.

## Consequences

- One server per machine to tune, dump and upgrade.
- Its major version waits for the slowest service that uses it.
- A bug in pushed code is a database server away from the services' data, not a login away.

## Rejected options

- **A database server per service.** Each moves to a new major version on its own, but every one costs memory and its
  own upgrade and dump.
- **Each service's own default.** Nothing to set up, but dumps, backups and upgrades then differ for every service, and a
  database file copied while it runs isn't a consistent copy.
