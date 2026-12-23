# ADR-0012: hardware decides which server runs a service

status: accepted
date: 2026-12-23

## Context

The servers stand in different homes and have different hardware. A service may need one server's GPU or disks, or the data that is
there.

## Decision

- A service runs where the hardware it needs is, and next to the data it reads.
- It runs on one server. Two kinds run on each: what belongs to a place, and what each server needs for itself.

Which server runs what is each server's import list.

## Consequences

- A household reaches some services over the internet, and loses those when the link is down.

## Rejected options

- **Each server runs everything for its own home.** Nothing depends on the link, but every home has its own copy of every service,
  its data and its accounts.
- **Everything on one server.** One machine to look after, but one server's hardware doesn't do every job.
