# ADR-0011: a base branch for each NixOS release

status: accepted
date: 2026-12-23

## Context

A fleet takes the base as a flake input, and its nightly update moves that input with nobody watching (ADR-0007,
ADR-0010). Each NixOS release renames, removes and changes the defaults of module options, so a module written for one
release can fail to evaluate on another, or evaluate and do something else. Fleets move to a new release at different
times.

## Decision

- The base has one branch for each NixOS release, named `release-YY.MM` after it, and no other long-lived branch. A
  branch holds modules written for its release alone.
- A fleet's input names the branch of the release its nixpkgs follows. The nightly update moves the base only along that
  branch; moving to the next release edits that line, together with the fleet's channel.
- The function that builds a fleet refuses to evaluate when the fleet's nixpkgs is of another release than its branch's,
  and names both.
- A new release's branch is cut from the one before it when that release's channel opens, and work moves to it. From
  then the older branch takes no more changes.

## Consequences

- No fleet gets modules written for a release it doesn't run, unattended or by mistake: a mismatched input stops the
  nightly update at evaluation, before any machine is touched.
- A fleet can move to a new release the day it ships, onto a branch already ported to it.
- A fleet that stays on an older release keeps that branch as it was frozen: no base fix reaches it until it moves.
  Between the channel opening and the release itself, that holds for every fleet still on the older release.
- Each branch keeps its own changelog; a branch's first entry says how a fleet follows the release's changes.

## Rejected options

- **One branch that follows the newest release.** One place to work, but a slower fleet's nightly update takes modules
  for a release it doesn't run, and either fails or changes behaviour with nobody watching.
- **A branch for the next release beside the release branches.** Porting starts before the next channel opens, but it is
  a branch no fleet may follow, which breaks whenever the unstable channel does.
- **Fixes copied to the older branch until its release's support ends.** Slower fleets keep getting fixes, but every fix
  is made and checked twice for as long as both branches live.
- **Version tags on one branch.** A fleet pins a tag and nothing moves under it, but then nothing moves at all: someone
  picks each new tag by hand, and security fixes wait for them.
