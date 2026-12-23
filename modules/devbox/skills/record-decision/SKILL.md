---
name: record-decision
description: Decide whether a choice needs a decision record (ADR), and write, change or replace one so that later sessions follow it. Use when a choice between real alternatives will shape several files, when someone explains the same "why" again, when code and a record disagree, or before going against a record.
---

# Record a decision

A record is for the next writer, who sees neither this conversation nor a line that would warn them. It says what holds
and why, so that they follow it, or know what they'd give up.

Follow the repository's own form and rules where it has them (`docs/README.md`, a template, the records already there).
What stands here is for where it doesn't.

## 1. Does it need one?

All three must be true:

- **There was a real choice.** You can name another way that a sensible person would take, and what it is better at.
- **It shapes several files,** and none of them shows it.
- **Someone writing something new would break it** without knowing it, and that would cost something.

Otherwise it has a better place:

| What | Where |
|---|---|
| a value or a setting | the code |
| why one line is as it is | a comment above it |
| a fact about a thing: a machine, an address, a measurement | the page about it |
| what the product does | the spec |
| good practice everywhere | nowhere |

When in doubt, no record. Each one costs attention in every session, and many weak ones hide the strong ones.

**A sign that one is missing:** the same unusual rule is written out in several places, or has been explained twice.

## 2. Look at what is there

Read the titles of all the records, and those near this one in full. Is it decided already? Does it go against one? Then
it isn't a new record but a change (step 6), or this place is an exception: that is a comment where it is made, never a
line in the record.

If a program can check it (a forbidden import, a missing setting), add that check too. A check holds better than any
text.

## 3. Write it

`docs/decisions/ADR-NNNN-a-few-words.md`, one decision each, with the next free number:

```markdown
# ADR-0009: a switch never cuts running work

status: proposed
date: 2026-12-23

## Context
What forces a choice. Two or three sentences.

## Decision
What holds, in the present tense.

## Consequences
What it gives, and what it costs.

## Rejected options
- **Restarting everything at once.** Its real advantage, and the fact that rules it out.
```

**The title is the rule.** Every session gets all titles and opens a record only when one concerns it. So the title says
what holds, as a sentence someone can keep or break without reading on: "a switch never cuts running work", not "restart
behaviour" or "use of systemd". At most about 12 words.

## 4. Check each line

- **It stands alone,** or names the record it rests on as `(ADR-NNNN)` without repeating it.
- **It is true for everything it covers,** the smallest and strangest case too.
- **It is a choice,** not a setting or its value.
- **A consequence comes from this choice:** it wouldn't be there had another option been taken. At least one is a cost.
- **It stays true** when a machine is renamed, a product swapped or a person leaves. So it names a kind of thing, never
  today's example. Today's facts may stand only under Rejected options, as the reason at the time.
- **It tells no history** and quotes nobody.
- **Each rejected option gets its best argument.** One that sounds stupid was described badly.

Check at its source every fact it rests on.

## 5. Have it approved

Show the person the title, what it means for them in plain words, what it costs and what was turned down. It becomes
`accepted` with their yes. Then add its title to the list in `docs/README.md`, and change the code that doesn't follow
it yet, or write a ticket for it.

Where the repository lets agents decide, accept it and name it in your report. Where it doesn't and there's no one to ask,
leave it `proposed`, say so in your report, and don't list it yet.

## 6. When it changes

An accepted record isn't rewritten: others rest on it, and the reason someone once had is what the next one needs.

- **Replace it:** a new record, with the old way among its rejected options and the fact that rules it out now. The old
  one gets the status `superseded by ADR-NNNN`, nothing else, and leaves the list. Search for its number, and look at
  every place and record that rests on it.
- **Code and record disagree:** one of them is out of date. Sessions tend to obey the text, even when that is the old
  one. Look at which changed last and why, and ask if you can't tell. With no one to ask, write new code like the code
  around it, leave the record and the existing code as they are, and report the disagreement.
- **You want to go against one:** read it in full first. If its reason doesn't apply here, it is an exception, with a
  comment. If its reason no longer holds, propose the new record before writing the code.
- **Follow what it is for, not its letter.** If keeping to the words would cost safety or something the person values,
  ask.

---
The three conditions and the plain form are from `domain-modeling` (mattpocock/skills), the mandatory cost and the fair
rejected option from `recording-decisions` (riekelt/technical-writer), both MIT. That sessions obey an outdated text
over working code: arXiv 2610.30571.
