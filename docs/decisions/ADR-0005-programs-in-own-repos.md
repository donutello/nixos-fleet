# ADR-0005: a program lives in its own repo

status: accepted
date: 2026-12-23

## Context

Some of what the machines and the people on them use is written by the maintainers themselves. Part of it is whole programs,
with their own language, tests and users; part is short code that joins two services of a fleet. Kept in the configuration, both
look the same, and every reader and every check of the configuration carries them.

## Decision

- A program that can be worked on and tested without a fleet has its own repo, with its tests, its docs and its skill.
- Where machines need the program, its repo also holds the module that sets it up, and whoever builds the machines takes that
  repo as a flake input: the base if the program is public, a fleet if it is private. Building the program runs its tests.
- Where only some projects need it, the configuration doesn't hold it: each such project installs it for itself.
- Code that has nothing to do without the fleet's services stays in the module it serves, whatever its size.
- The same holds for programs and skills from others: the configuration installs what every project uses, and a project
  installs the rest.

## Consequences

- The configuration can be read and checked without reading the programs, and a program can be changed and tried without a
  fleet.
- A program can be used by someone who has no fleet.
- A change to a program reaches the machines only when the lock moves to it.
- A private program reaches only the fleets its maintainers let read it, and their machines need a key for that.
- Two projects can hold different versions of the same program or skill, each updated on its own.

## Rejected options

- **Everything in the configuration.** One commit changes a program and its module together, but the program's files are
  packed into the configuration's, where its own tools can't open or run them.
- **A repo for each piece of code, however small.** One rule with nothing to judge, but code that joins two services can
  only be tested beside them, and each change to it would cross two repos.
- **One repo for all the programs.** One place to look, but a project that wants one program gets them all, and their
  versions move together.
