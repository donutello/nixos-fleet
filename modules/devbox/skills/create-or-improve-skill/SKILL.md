---
name: create-or-improve-skill
description: Create a new skill, or change one so that a mistake a person corrected doesn't come back, and show by trying it that it helps. Use when a person asks to create, write or improve a skill, corrects work done with one, or when the same correction comes a second time.
---

# Create or improve a skill

For a new one, begin with the last section.

A skill improves through what a person says about its results. What you think of your own work is no such source: skills
that models write for themselves don't help on average, those that people have worked over do.

## 1. What did the person say?

If they said it just now, you have it. For earlier sessions:

```sh
python3 <this skill's folder>/said.py <skill> --days 60
```

It prints what they typed after the skill was used, and nothing an agent wrote. Most of it is ordinary talk. Pick out
where they reject, change or repeat something. Those are your cases: what was asked, what came out, what they wanted.
No such place? Then there's nothing to improve: say so.

Do you know why they wanted it otherwise? If it could mean two things, ask.

## 2. Where does it belong?

Read the whole skill, then find the cause:

| Cause | What to do |
|---|---|
| The skill says something wrong or unclear | correct that sentence where it stands |
| It says it, but too late, too softly or among too much | move it to the step it is about, or cut what surrounds it |
| It says it clearly, but the session didn't do it | have a program check it, or make it part of what the step produces |
| It says too much, and the session got lost in it | take out what a session does right anyway |
| It says nothing about it | add it, as the last resort |
| The skill wasn't loaded | mend its description: when to use it, in the words people use |
| It is about one project, or about this person everywhere | not the skill: the project's `AGENTS.md`, or their own file |

## 3. Change it

- **Write the rule behind the correction,** not the correction. "The chart needs a title in Russian" may mean: labels are
  in the language of the document. Would it help in a job that looks quite different? Does it still hold there?
- **Say what to do, and why.** "Write one line for each finding" works better than "don't be wordy". The reason lets a
  session decide a case you didn't think of.
- **One place for each rule.** If one is there already, sharpen it. Never leave the old sentence beside its correction.
- **Leave alone what nobody complained about.** Rewriting the whole loses details that someone once needed.
- **Keep it to about a page and a half.** When it grows past that, something else has to go.

Keep a copy of the old folder first, then check, with the names of the corrected job:

```sh
python3 <this skill's folder>/check_change.py <old folder> <changed folder> --job <project> <file> <person>
```

It fails on what belongs to one job only, and on a skill that grows too long.

## 4. Try it

Take two tasks: the one that went wrong, and a different one the skill is also for. Give each to fresh sessions with the
`hand-off-task` skill, three times with the old skill and three times with the new one. The brief holds only the task and
the skill's folder, not what you hope to see. Read all twelve results.

- **The old one does it right too?** Then your change isn't what was missing. Take it back and look for the cause again.
- **The new one helps in some runs only?** The wording doesn't bind yet. Make it clearer, not longer.
- **The other task got worse?** The rule is too narrow or too strong.

After three rounds without success, tell the person what you tried. A wrong command or fact needs no such trial: run the
command, or look it up.

## 5. Have it approved, and do the work again

Show the person what they said, the lines before and after, and what the trial showed. With their yes, change the skill at
its source: in the project's `.agents/skills/`, or for a skill of the box in the repository it comes from, as a proposed
change (`use-github-and-forgejo` skill).

Then do the corrected work again from its original task, with the new skill. Don't patch the old result: only a new
one shows that the skill now does it.

## A new skill

First look for one (`find-skills`). Then let a session do the task without any skill, and see what goes wrong: only
that belongs in it. Take what it says from a person who knows the work, or from documentation you checked, not from
memory. Name it for what it does, keep it to one job, and go on from step 3.

---
Adapted from `skill-creator` (anthropics/skills, Apache 2.0), and from `writing-skills` (obra/superpowers) and
`writing-for-agents` (mattpocock/skills), both MIT. That skills written by models for themselves don't help: arXiv
2602.12670.
