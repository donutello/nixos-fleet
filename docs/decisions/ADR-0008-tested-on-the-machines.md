# ADR-0008: a configuration is tested on its machines

status: accepted
date: 2026-12-23

## Context

A configuration's bugs show when it runs. Booting the machines in virtual machines to test them costs code in every
module and time and memory on the build server, and the hardware the services use can't be brought into one.

## Decision

- The gates prove that every machine's configuration evaluates and is well formed. They build no system, and no module
  carries a virtual-machine test.
- Everything a person would notice is a scenario in the fleet's repository, with its steps and its expected result,
  written from the fleet's spec rather than from the code.
- After each switch, the scenarios run on the machines themselves, signed in as a real person with a credential made
  for the run and removed after it.
- A service the scenarios find broken is fixed on the machine, or the machine boots its previous system meanwhile.

## Consequences

- A change merges without waiting for test machines to boot.
- A bug can reach a machine and stay there until the scenarios run.
- The tests see the real hardware and the real data.

## Rejected options

- **Virtual-machine tests, nightly or on every change.** They catch a broken service before it reaches a machine, but
  they add code to every module, take the build server's time and memory, and hold back deploys, while a service down
  for a while rarely costs anything.
- **Reading every change before it runs.** It needs no test machinery, but bugs show when the code runs, not when it is
  read.
