# ADR-0020: settings live in the configuration

status: accepted
date: 2026-12-23

## Context

Many services keep settings in their own database and change them in an admin page. Set there, they are lost on a fresh
install, unseen by review, and different between two installs of the same configuration.

## Decision

- A service's settings are written in the configuration, never in its admin page. What is made by hand there is
  accounts (ADR-0029).
- Settings that a service keeps only in its own database are written there at each start from the configuration, and
  what was changed by hand is overwritten.
- A service's plugins and apps come from the configuration, and its own store is off.

## Consequences

- A fresh install comes up with every setting, and review sees every change.
- A setting changed in a service's page is undone at its next start.

## Rejected options

- **Setting up in the admin page once.** The quickest way, but a fresh install starts without it, and nothing records
  what was set or why.
- **Backing up the settings with the data.** A restore brings them back, but a fresh install still lacks them, and a
  restore carries an old version's mistakes forward.
