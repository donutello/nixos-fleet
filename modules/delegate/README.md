# delegate

`delegate` hands small tasks to fresh sessions of the local model, waits, and writes each answer beside its brief. It is the one
way an agent hands work to another session: the agents' built-in subagents are off, so all of it goes through the box's
queue and is counted there. Only Claude Code's can be turned on, person by person
([agent-runtime](../agent-runtime/README.md#what-the-agents-may-do)). A session that was handed a task can't hand it on;
the command refuses.

When to hand something off, and how to write a good brief, is in the `hand-off-task` skill. This page is about the command.

```sh
delegate handoff/names              # every brief in the folder, side by side as the queue has room
delegate handoff/names/first.md     # one
```

It is a command, not a tool server, because a task can wait longer for its place than a tool call may last.

## A brief

A brief is a Markdown file: what is wanted, with a head that says which of two kinds it is.

**A question** is answered from a copy it can read and not change. It makes no ticket, branch or merge.

```markdown
---
sees: [app, app/docs/spec.md#Signing up]
answer: [done, partly, missing]
---
Does the code do this? **R12:** ...
```

**An edit** becomes a ticket, which [agentq](../agentq/README.md) builds in a worktree, checks, has reviewed and merges like any
other.

```markdown
---
touches: [app:src/names.py]
check: python3 -m pytest tests/test_names.py
---
Rename ...
```

| Field | For | Meaning |
|---|---|---|
| `sees` | question | The repositories, files or spec parts it starts with. Empty: only the brief. Files git ignores and files that look like secrets are left out |
| `answer` | question | The words one of which the answer must begin with |
| `touches` | edit | The only files it may change, as `REPOSITORY:PATH` |
| `check` | edit | The command that passes only when it is done |
| `spec` | edit | The spec parts it serves, as `PATH#HEADING` |
| `reviewer` | edit | Who must approve the change, besides the box's person |
| `kind` | edit | A name to count first tries under; `task` by default |
| `role` | both | Who does it, by role and never by model: `cheap-reader` for a question, `writer` for an edit |
| `priority` | both | 0, the first, to 4; 2 by default |

Every brief is read before the first is sent, so a fault in one stops the command with nothing running.

A session of the local model also gets the project's web search and browser, where the project selects them. It gets none
of the other tool servers.

## The answer

`first.md` gets `first.answer.md`. Its last line marks the brief it answers, so a second run sends only briefs that have no
answer or were changed since. After an interruption, run the same command again: the sessions went on without you.

- **A question's answer is checked:** it begins with one of the allowed words, and every line it quotes as `path:line: text`
  stands there. One that fails goes back once with what was wrong. If it fails again it is written down with its faults on
  top.
- **An edit's answer** holds the check, what it printed, and the command that shows the change. Its check having passed is
  not a review.

The command ends with 0 when all went well, 1 when something failed, and 130 when it was interrupted.

Briefs, answers and the queue's records live in the workspace, which isn't backed up. Whatever is worth keeping belongs in
the repository.
