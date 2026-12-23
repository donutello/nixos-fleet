# ADR-0029: state is declared or deleted

status: accepted
date: 2026-12-23

## Context

A machine is rebuilt from this repository, and what its services write isn't in it. The servers are in different homes.

## Decision

- Everything a service keeps outside the configuration is named in its README, with whether it is backed up and how it is restored.
- If a service has accounts, its README says how to add and remove one. If it hands out tokens or keys, its README says how to issue,
  revoke and rotate one.
- A person's account, an admin's included, is made by hand by an admin, never by a sign-up or from the configuration.
- Each server's state is backed up to another home every night, with people's own files.
- The receiver takes only new snapshots: a sender can't delete or change what is there, so a stolen login can't wipe the history.
  Only the receiver prunes. A repository that is missing is a failure, never made anew.
- Not backed up: what can be downloaded or made again, such as media, certificates and caches.

## Consequences

- One lost home leaves another's copy.
- What isn't backed up is fetched again after a loss.

## Rejected options

- **Accounts in the configuration.** They are rebuilt with the machine, but every copy of the repository would list who they belong to.
- **Backing up everything.** Nothing is fetched again, but most of the data is what can be.
- **Senders that prune their own copies.** One job per server, but a stolen login could delete the whole history.
