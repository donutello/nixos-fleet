---
name: hand-off-task
description: Give one small piece of work, an edit or a question, to a fresh session of the local model and get back something you can check. Use when another skill says to, when many alike questions can be answered side by side, when finding an answer means reading far more than the answer is worth, or for a stated edit to named files.
---

# Hand off a task

A fresh session knows nothing of yours. That is its use: it reads without your assumptions, and what it reads doesn't
fill your memory. It is also its weakness: what you don't tell it, it guesses.

## 1. Is it worth handing off?

**Yes:** the answer is much shorter than the reading behind it; many alike pieces; an opinion that shouldn't know yours;
an edit you have already decided, to files you can name.

**No:** you need the material itself for your next step; it is two or three files or one search; explaining it takes as
long as doing it; the pieces depend on each other.

**Building something of several parts** is `split-work` and then `build-tickets`, which run whole sessions side by side and
review each one. This skill is for the single piece.

Decisions stay with you. A session can list the ways or argue against one; it doesn't choose for you. A session that was
handed a task can't hand it on: do it, or say what you lack.

## 2. Write the brief

One file for each task, in a folder of its own: `handoff/<what>/<name>.md`.

```markdown
---
sees: [app, app/docs/spec.md#Signing up]
answer: [done, partly, against, more, missing, unclear]
---
Does the code do this? **R12:** Signing up with an address already in use shows the same message as a new one.
...
```

- **`sees`:** the repositories, files or parts it starts with, as a copy it can read and not change. Leave it empty for
  a session that should know only the brief. Is there something it must not learn, such as your opinion, an earlier
  answer or the person's own idea? Then check that neither the brief nor what it sees gives it away.
- **`answer`:** the words one of which its answer must begin with, if there are such.
- **For an edit,** `touches` (the only files it may change) and `check` (a command that passes only once it is right)
  take the place of `answer`.

The text says, in this order:

1. **The one thing you want,** and what it is for. Two things are two briefs: judging four or five points at once, every
   model tested got markedly worse.
2. **What it needs to know** and can't find: exact names, values, the error as it was printed, what is already ruled
   out. Point to files instead of retelling them.
3. **Where to look first,** and what to leave alone. Write a hard limit as an order, with its way out: *Don't change the
   table until the backup has run; if it hasn't, stop and say so.* "The backup may not have run yet" gets read and
   ignored.
4. **What to give back,** in which form, with a short example if the form is new. For a question always: *quote every
   line you rest on as `path:line: text`; say what you searched for and didn't find; say what you couldn't settle.* Set
   the bar: *"done" only if you saw all of it; partly, implied or unclear is not done.* Small models gain most from such
   plain rules.
5. **A way out:** *if something is missing or doesn't fit, stop and say what. That is a good answer; a guess isn't.*

Read it once as someone who knows nothing else. Is there a word only you understand? A hint of the answer you hope for?

**Many alike:** write one, send it, read the answer, mend the brief, then write the rest. A fault in it costs one
session instead of thirty.

## 3. Send it

```sh
delegate handoff/<what>             # every brief in the folder, side by side as the queue has room
delegate handoff/<what>/<name>.md   # one
```

It waits, however long the queue is, and writes `<name>.answer.md` beside each brief. Run it again after an
interruption: only briefs without an answer are sent.

It checks what a program can: that an edit's `check` passes; that an answer begins with one of its words; that every
quoted line really stands where it says. What fails goes back once by itself, with what was wrong.

## 4. Read what comes back

An answer is a claim, however sure it sounds.

- **An edit:** read the change, not only the check's result.
- **A question:** open the quoted lines. They are real, but do they show what it says they show?
- **"There is none", "everything is fine":** the easiest thing to say without looking. See what it searched for, and
  look yourself in one place where you'd expect it.
- **Something you will build on,** or that you didn't expect: have a second session try to show that it is wrong, or ask
  a different model. Sending the same brief again only evens out luck: a mistake this model tends to make, it makes
  again.
- **Many answers alike:** check a few closely, the odd ones first. If one is wrong in a way the others could be too, the
  brief is at fault: mend it and send them all again.

## 5. When it fails

Something has to change before it is sent again: say what it lacked, or cut it smaller. After the second failure do it
yourself. When a whole kind of task keeps failing, tell the person; only they give it to another model.

Delete the folder when its answers are used up, unless a skill keeps them.

---
Adapted from `research` (warpdotdev/common-skills), `subagent-driven-development` (obra/superpowers) and
`doubt-driven-development` (addyosmani/agent-skills), all MIT. One question to a brief, the plain bar and the doubt
about repeating follow arXiv 2606.29920; limits written as orders follow arXiv 2608.24569.
