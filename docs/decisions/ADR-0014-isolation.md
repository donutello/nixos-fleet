# ADR-0014: a service gets the lightest isolation that runs it

status: accepted
date: 2026-12-23

## Context

Some services need their own users, network or system, some need a GPU the server uses too, and some need a kernel other than the
server's.

## Decision

- A service that needs nothing of its own runs on the server under its own unit.
- What needs its own users, network or system and runs on the server's kernel is a NixOS container, declared in this flake. It has a
  private network, and a user namespace unless it uses a GPU: then it gets only the device nodes it needs and limits on memory.
  Kernel modules, drivers, kernel parameters and disks are the server's.
- What needs another kernel runs in a VM.
- Where building a program here would gain nothing and its upstream ships an OCI image, it runs from that image.

## Consequences

- One GPU driver serves the server and every container at once, and a GPU's user-space libraries match its loaded driver.
- A container shares the server's kernel. Without a user namespace, root inside is root to that kernel.
- A GPU given to a VM is taken from the server and from every other guest.

## Rejected options

- **VMs for everything.** They isolate better, but a GPU given to one is taken from all the rest.
- **User namespaces for GPU containers too.** Root inside would be nobody outside, but the device nodes' owners map to nobody.
