---
name: split-work
description: Split a spec, a plan or the current conversation into small tickets that separate sessions can build side by side, each with its own test, its files and what it waits for. Use when work is too big for one session, or when someone asks to break something down.
---

# Split work into tickets

The result is a set of tickets in the workspace's `tickets/` folder. The sessions that build them see only their own
ticket and the parts it cites, so a ticket carries every decision its builder can't make alone, and nothing else.
This skill splits; it builds nothing.

## 1. Number what is asked

Every requirement needs a number, so a script can tell whether anything was dropped.

- **A spec** has them already, as `**R12** <one thing that can be tested>`, under `##` parts. If it doesn't, add them
  without changing what it says. A line that can't be tested is a question for its person, not a requirement.
- **A plan or a conversation:** write `plans/<name>.md` in the workspace in the same form, and have the person confirm
  the list before splitting.

## 2. Lay out the pieces

Read the code the work touches, its `AGENTS.md` and its decisions. Then decide which files will exist and what each
one is for. Files that change together stay together. Settle the names and types that more than one ticket will use.

If the change would be easy in differently shaped code, the first ticket reshapes the code and changes no behaviour.

## 3. Cut

- **Each ticket goes through every layer it needs** (storage, logic, screen, test) and ends with something that can be
  run or seen. "All the tables" is a bad ticket; "a person can create an account" is a good one.
- **It is the smallest piece with its own test that a reviewer could turn down while accepting the one next to it.**
  Set-up and docs go into the ticket that needs them.
- **It is too big** if it needs more than about five files, more than three requirements, or an "and" in its title.
- **It waits for another ticket if it uses that one's result, or relies on something that one changes,** even when they
  share no file: such work merges cleanly and breaks together. It waits for nothing else. Order by habit makes a queue
  out of work that could run at once.
- **Two tickets that edit the same file never run together.** If many share one file (a route list, an index), let the
  first ticket make a place each can add its own file to, or give the shared edit to one last ticket.
- **Risky and uncertain tickets go first.**

**One mechanical change across the whole codebase** (a rename, a changed type) can't be cut this way, because the first
piece breaks every caller. Use three steps: add the new form beside the old; move the callers over in batches, one
ticket each; delete the old form in a ticket that waits for every batch.

## 4. Look for what nobody mentioned

List up to five things the requirements don't mention that are likeliest to go wrong for a real user: an empty input, the
same request twice, a lost connection. Give each to the ticket that owns that code, as a test. If the right behaviour
isn't obvious, ask.

## 5. Write the tickets

```sh
TICKETS_DIR=tickets tk create "<what works afterwards>" -t task -p <0-4>
TICKETS_DIR=tickets tk dep <ticket> <ticket it waits for>
```

Fill in each file's frontmatter (`spec`, `touches`, `role`) and these sections:

````markdown
## Goal
What works once this is done, seen from outside, with the exact values from the spec. What to leave alone.

## Uses
Exact names and types from the tickets this one waits for, or from existing code.

## Gives
Exact names and types later tickets rely on.

## Proves
- R12: tests/test_signup.py::test_rejects_a_taken_name
- unasked, the form is sent twice: tests/test_signup.py::test_second_submit_changes_nothing

## Check
```sh
pytest tests/test_signup.py
```
````

- The builder should be able to write exactly one reasonable thing from it. "Handle edge cases" decides nothing. A
  finished function body does the builder's work: give the name, the types and the test instead.
- A test checks what the code does from outside, with a value from the spec, never how it does it. It should fail
  on code that is nearly right: the boundary, the second time, the wrong person. Nothing after it catches as much.
- A name in **Uses** is spelled as in the other ticket's **Gives**.

Then plan each one: `agentq --workspace "$PWD" replan <ticket>`.

## 6. Check the split

```sh
python3 .agents/skills/split-work/check-split.py            # every repository's docs/spec.md or docs/spec/
python3 .agents/skills/split-work/check-split.py plans/<name>.md
python3 .agents/skills/split-work/check-split.py '<repository>/docs/spec.md#<Part>'    # a later, smaller change
```

It fails when a requirement has no ticket or no test, a ticket cites something that isn't there, tickets wait in a
circle, or a Check can't run or already passes before the work. It prints which tickets can run together. If that is
one after another, look again for waits and shared files that aren't needed.

Read the tickets once more against the spec yourself: the script counts requirements, it can't tell whether a test is a
good one.

## 7. Show it

Show the person the titles, what each delivers, what it waits for, and which run together. Ask whether any should be
merged or split. With no one to ask, go on.

---
Adapted from `to-tickets` (mattpocock/skills) and `writing-plans` (obra/superpowers), both MIT.
