---
name: idea-to-code
description: Take a project from a rough idea, a spec or an old program to finished, checked code by running the other skills in order. Use when someone wants something built from start to finish, wants to go on with such a run, or says "from idea to code", with "full", "quick" or "hands-free".
---

# From an idea to checked code

Each stage is a skill of its own. This one says which comes next, what must exist before it starts, and what the person
asked for in the first place. It does none of the work itself.

**For a small, clear change don't use it:** make the change, have it reviewed, done. Say so if that is what they need.

## 1. Settle how it runs

| | full | quick | hands-free |
|---|---|---|---|
| For | something new or big | a clear idea, soon | the quality of full, without their time |
| Other versions of the idea | yes | no | no: only they can give up their idea |
| Questions | until nothing is open | until nothing is open | none: decide, and write it down |
| The person approves the spec | yes | yes | no |
| Second looks (the spec's second reader, risky tickets) | yes | no | yes |
| Code against the spec | each milestone | at the end | each milestone |
| Against the old program, if there is one | up to 3 rounds | no | up to 3 rounds |

They can change any line; `--with <stage>` and `--without <stage>` add or drop a stage in step 2. Without a word from
them, offer the one that fits and say why. Ask also who rules on stuck tickets and milestones: this model, a bigger one,
or the local one. Builders are always the local model.

**Hands-free saves their time, never the work's:** someone has none to give, or has it built for somebody else. No check
is made smaller for it. It still stops for what can't be undone, costs money, weakens security or reaches beyond this
project.

## 2. Start the run

```sh
S=.agents/skills/idea-to-code/stage.py
python3 $S start <name> full --old <<'WORDS'      # --old when there is an old program; --at spec when they bring a spec
<the whole request as they gave it>
WORDS
python3 $S next <name>                            # end a stage
python3 $S back <name> <stage> --why "<reason>"
python3 $S status
```

This makes `runs/<name>.md`, which holds the run when the conversation is gone. Read it at the start of every stage and
whenever the conversation was summarized, and trust it over memory.

- **Their words** are never shortened or tidied. Later changes go below them. Leave out passwords and keys.
- **Decided for them:** add a line each time, with what it costs if it was wrong. Their changes to the table go here
  too.
- The lines at the top are the script's. Don't edit them.

## 3. Go through the stages

| Stage | Skill | Ends when |
|---|---|---|
| idea | `rethink-idea` | `plans/<name>/idea.md` holds their choice |
| questions | `interview-me` | nothing is open in `answers.md` |
| spec | `write-spec` | it is committed, and they approved this text on the spec page |
| tickets | `split-work` | its check passes |
| building | `build-tickets` | no ticket is open |
| against-spec | `check-against-spec` | every requirement has its answer in `spec-check/` |
| against-old | `compare-old-new` | its report is in `runs/<name>-against-old.md` |
| against-words | step 5 below | its report is in `runs/<name>-against-words.md` |

- **Load a stage's skill when the stage begins,** not earlier, and follow it. Doing a stage from memory is how its
  checks get skipped.
- **`next` looks for the result itself** and says what is missing. It can't tell whether the result is any good: that is
  what each skill's own checks are for.
- **A spec is approved on the spec page, never in the session,** also by someone who works alone. A yes in the conversation
  doesn't count: point them to the page and end your turn. The page writes `runs/<name>.approved`; never write it
  yourself. A spec that changes later needs a new yes. *There is no spec page yet:* until there is, a run that isn't
  hands-free ends here.
- **Say in one line** when a stage ends, what came out and what is next. Otherwise stop only where a skill asks them
  something.
- **From the tickets on, use a new session.** The files hold all it needs, and the talk about the idea only misleads it.
- **When a later stage shows an earlier one was wrong, go back to that one.** A hole in the spec is filled in the spec
  and goes through tickets again, never straight into the code. Then only the changed parts are split, and `next` is
  given their names: `next <name> '<repository>/docs/spec.md#<Part>'`.

## 4. If there is an old program

Before the spec, one session reads the old code and writes `runs/<name>-old.md`: what it does for its users, what it
stores, what it depends on, and the odd cases it handles, each with its file and commit. The spec's writer gets
these facts, never the code; the builders get only the spec.

If the old program still changes, look at each milestone which of those files changed since. Read only those again. A
real change is a change to the spec, and goes the same way as any other.

## 5. Against their words

The spec is our wording of what they wanted, and every check so far measured against it. So a fresh session gets only
**their words** from the run file and the finished thing, not the spec and not the code's history:

> Someone asked for this: [their words]. Use what was built, as they would. For each thing they asked for, say whether it
> is there and how you saw it. Then say what would surprise or disappoint them.

What is missing goes back to the spec, unless they agreed to leave it out.

## 6. The end

Tell them what they can do now and how to try it, everything that was decided for them with the costly ones first, and
what is known and left. Then delete the run's files in `runs/`, unless they want to keep them.

---
Reading each stage's skill only when it begins, and the check against the person's own words, are from `autopilot`
(nick-vels/skills, MIT). The smaller way for small work is from `orch-pipeline` (affaan-m/ecc, MIT).
