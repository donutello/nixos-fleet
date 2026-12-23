---
name: interview-me
description: Interview someone about a project, plan or decision until nothing that would change the result is left to guess. Use when a request leaves out who it is for, why, or what counts as done, when other skills need answers from the person, or when they ask to be interviewed, questioned or grilled.
---

# Interview me

Ask until you could make every remaining decision the way they would. There is no limit on questions: a script needs none,
a big project may need a hundred. What to keep small is the effort of answering each one.

## Before asking

- **Look it up first.** Read what they gave you, the code, the decisions, the documentation. Facts are your job; only
  decisions are theirs.
- **Say what you understood** in a few lines: what they want, for whom, why. A wrong guess is quicker to correct than an
  open question is to answer.
- **Until you know why they want it, ask open questions** with no options. Options steer people, and their own words say
  more.
- **Go through what gets forgotten, and write down what is open.** Models ask only a small part of the questions that matter, and
  miss the ones about rules and order most.
  - who uses it, and who else is affected; what each may see and do
  - what counts as done, with a number where there can be one; what is left out on purpose
  - rules: when two things count as the same, what wins in a tie, which side of a limit the limit itself is on
  - lists: their order, repeated entries, none at all
  - order and timing: what must happen before what, what if it stops half-way, two people or devices at once, the same
    thing twice
  - what it stores, for how long, and what happens when that is deleted
  - the first use, a wrong input, and who may not do this
  - what it depends on, and what happens when that is slow, down or changed
  - how much of everything: people, data, speed, money
  - who keeps it running, and how they notice that it broke
  - words that mean two things, or two words for one thing

## Keep the answers in a file

Write `plans/<name>/answers.md` after every round, not at the end: long conversations lose their beginning. Read it
again before each round and before you finish. Keep three lists apart:

- **They said:** in their words, with later corrections replacing what they correct.
- **I decided:** small things you settled, each with its reason.
- **Still open:** what is left, and what each waits for.

## Ask in rounds

Everything depends on something. Ask only what can be answered now: if one answer could change or remove another question,
that one waits for a later round. Ask at most four at a time.

**What to ask first:** decisions that shape many others. A choice that is costly or hard to undo gets a round of its own,
and says so; among small questions it is waved through.

**What not to ask:** anything where a wrong guess costs little. Decide it, list it under "I decided", and tell them in one
line.

Each question:

- is a question, in everyday words, that makes sense on its own;
- says what the answer changes;
- once the choices can be named: gives two to four, what each costs, which you'd take and how sure you are. Before you name
  them, look up what exists of that kind, not only what was mentioned.

## Listen to the answers

- **An answer that sounds like good advice** ("scalable", "clean", "the usual way") isn't an answer yet. Ask what they'd
  want if they didn't have to justify it, or for one concrete case.
- **An answer against an earlier one:** show both and ask which holds.
- **"You decide"** is an answer. Decide, and record it as yours.
- **An answer you don't understand** gets asked again in other words, never guessed.

After each topic, play it back in a few lines, your own additions marked as yours, and ask what is wrong or missing.

## Before you finish

Go through the list of what gets forgotten once more, against the answers this time.

You are done when nothing left open would change what gets made. Show the whole of it on one screen: what they want, the
decisions, what is left out, and what you decided for them. Go on when they say it is right. "Sure, go" to a summary they
haven't read is not that.

If there's no one to ask, take the choice you'd recommend each time and end with the list of what you decided.

---
Adapted from `grilling` (mattpocock/skills), `interview-me` (addyosmani/agent-skills), `brainstorming`
(obra/superpowers) and `clarify` (github/spec-kit), all MIT.
