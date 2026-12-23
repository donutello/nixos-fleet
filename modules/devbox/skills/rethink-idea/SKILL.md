---
name: rethink-idea
description: Take someone's idea for a thing to build, find what they really need from it, and set real alternatives beside a completed version of their own idea, so they can choose. Use before a spec, when an idea is a rough dump, when someone doubts their approach, or when they ask for other ways to do it.
---

# Rethink an idea

The person gets up to three versions to choose from: **A**, their own idea with its gaps filled, and **B** and **C**, which
meet the same need in another way. A is always made, so rethinking never costs them their idea.

Polishing is the failure to avoid: a session that has read an idea gives back that idea, better written. So B and C are
made by sessions that never see it.

Skip this when there is one sensible way to do the thing. Say so and go on to the spec.

## 1. Separate the need from the idea

Read everything they gave, their code included. Sort it:

- **Need:** what should be possible afterwards, for whom, and why; in their words, in their order.
- **Limits:** what any answer must respect (money, hardware, law, a date, a system it must work with).
- **What they have:** data, machines, skills, code that could be used.
- **Wishes:** what they'd like but could give up.
- **Their solution:** everything about how.

The test for a limit: would they turn down an answer that met the need and broke this? "It must run on my server" may be a
limit or a habit. For each one you can't tell, and for anything missing whose answer would change the versions, load the
`interview-me` skill. Then show them the need and limits, and correct them until they agree.

Write all but the solution to `plans/<name>/need.md`. **Don't write the solution to a file yet**, and check that the need
doesn't give it away: "sync notes between my devices" does, "read any note on any device" doesn't.

## 2. Find what exists

Look up how others meet this need, and whether something finished already does. Search for the need, not for their
solution. Add what you find to `plans/<name>/found.md`, with links. If their solution shows in it, take it out.

## 3. List the approaches

Think of three ordinary people who have this need in different ways, such as someone who meets it daily at work, someone
who hates computers, someone with no money for it. Not famous inventors: those bring less variety. Give each to a fresh
session, with `need.md` and `found.md` and nothing else:

> You are <person>. List eight ways to meet this need, one short line each. They must differ in **how they work**, not in
> tools or looks. Include using something that exists, building nothing, and taking something away. Beside each, guess how
> likely it is that someone would suggest it; at least half must be unlikely.
> Then read your list again. Name what most of the ways share that the need doesn't ask for, and replace the ones that
> are alike with bolder ones. For each that is left, say what makes it work and what must be true for it to work. Don't
> judge them.

Join the three lists and merge the ways that work alike.

## 4. Pick two

Drop those that break a limit. From the rest choose the two that differ most in how they work, from their solution and
from each other: B is the one you'd bet on, C the bolder one. If only one real alternative is left, make only B.

## 5. Write the versions

You write A: their idea, its gaps filled, nothing replaced. B and C each go to a fresh session with `need.md`, `found.md`
and the one line of its approach. Start those in an empty folder, away from the project. No version is judged, shown or
read by another writer until all are finished.

Each is one page in the same form:

- **What you get:** one concrete scene of someone using it.
- **How it works:** the parts, what each does, and what is taken ready-made.
- **What it asks of you:** money, hardware, upkeep, and how long until it is useful.
- **What it can't do.**
- **What it bets on:** the one thing that sinks it if false, and the cheapest way to find out.

## 6. Test them

- **Is B or C really A again?** If the parts and how they work match, have it written once more from another approach on
  the list. If that fails too, drop it and tell the person their idea is where the need leads.
- **What is the strongest case against each?** Ask a fresh session about all of them at once, without saying whose is
  whose. Check any fact that would decide the choice.

A version whose facts turn out false is fixed or dropped. One that is only unproven stays, with its bet named: anything
new is unproven.

## 7. Let them choose

Show the versions side by side: what each gives, costs and bets on, and what they'd lose from their own idea. Then the
strongest objection to each, and the one you'd take and why. Be honest when that is A.

They can take one, or one with a part of another. Make sure a borrowed part still works without the design it came from.

Write the choice to `plans/<name>/idea.md`: the chosen version, what was turned down and why, and the bet to test first.
That is what the spec starts from.

If there's no one to ask, make A alone.

---
Ideas from `adhd` (UditAkhourii), `ce-ideate` (EveryInc), `idea-refine` (addyosmani/agent-skills) and `cross-critique`
(warpdotdev/common-skills).
