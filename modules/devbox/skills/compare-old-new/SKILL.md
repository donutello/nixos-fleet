---
name: compare-old-new
description: Compare a program with the one it replaces, by running both on the same cases and reading where that isn't possible, and pass what the new one misses back to its builders without showing them old code. Use after a rewrite or a port, before the old version is switched off, or when someone asks what a rewrite lost.
---

# Compare the old with the new

The old program has met situations nobody wrote down. This finds the ones the new program doesn't handle.

The old one is evidence, not the standard: the spec and the decisions say what the new one should do. Whoever reads old
code here never writes the new code, or the old shape comes back with it.

## 1. Settle what is compared

- **Both versions,** each pinned to a commit.
- **What one case is:** a command with its input, a request, a page, a file it makes, a machine's evaluated settings. "The
  whole app" can't be compared.
- **What may differ,** each with its reason, written down before the first run: times, made-up IDs, wording, an order
  nobody relies on. Adding to this list later, because a difference is in the way, is how a fault gets through.

## 2. List what the old one does

Its commands, pages, addresses, scheduled jobs, settings, stored data, and the messages it sends. If its facts were
collected for the spec, start from those and read again only the files that changed since.

Each entry ends as **run**, **read**, **dropped on purpose** or **not compared**. None disappears.

## 3. Run both where you can

- **Copies only,** never the version people are using, with outgoing mail, payments and calls to others cut off.
- **Cases from real use first:** logs, stored data, its own tests, reported faults. Then for each entry: nothing, too much,
  the same thing twice, two at once, stopped half-way, someone who may not, and what happens only once a month or a
  year.
- **Where rewrites slip most:** numbers written unusually (a space in front, a decimal where a whole one belongs),
  rounding, dates, empty against missing, letters outside English, broken input.
- **First show that the comparison can fail.** Run the old one against itself: what differs is noise. Fix its cause (the
  clock, a random number, another service's answer recorded once and given to both) instead of ignoring that part, or
  faults there stay hidden. Then put three or four faults into a copy of the new one, such as a wrong limit or a lost
  error; the cases must find each, or there are too few of them.
- **Compare all of what came out, what was stored, what was sent, and how it failed,** not only whether it succeeded.
- What the old one does is what it did when it ran, never what its code seems to say. A case in which it crashed or gave
  no answer has tested nothing; it isn't a match.
- **Tests carried over from the old one prove little by themselves.** Check that each still asks as much as it did.
- **Cut each difference down** to the smallest case that still shows it, and put those with one cause together.

Report how many cases ran beside how many differed. No difference in nine cases says little.

## 4. Read where you can't

Give each remaining entry to a fresh session with the `hand-off-task` skill. It gets both versions of that entry.

> List every situation the old code deals with here: each check, limit, retry, fallback and special case, each comment
> that says why, and each fix in its history. For each, find what the new code does in that situation, and quote both
> places. The new code may do it elsewhere or make it impossible: say which, and how you know. Judge what happens, not
> how the code looks.

## 5. Sort each difference

A fresh session first tries to show that the difference isn't real. What is left is one of these:

| Kind | When | What happens |
|---|---|---|
| dropped on purpose | the spec or a decision says so; name the line | nothing |
| missed | someone would meet it, and the spec's goal suffers | goes back (step 6) |
| old one better | both work, the old way serves people better | goes back, or to the person if the spec would change |
| old fault | the spec says the new one is right | nothing, unless stored data or someone else relies on it |
| can't tell | the spec doesn't settle it | the person decides |

Never call something dropped or a fault because that seems likely.

## 6. Pass it back as a kind of situation

The builders get neither the old code nor how it solved this. They get:

> **Kind:** the same message can arrive twice.
> **For example:** a payment notice is sent again after a time-out, and the order is marked paid twice.
> **Should be:** the second one changes nothing.

No names from inside the old code, and no steps. Names others rely on, such as a file format or a command, may stay. A
fresh session that hasn't seen the old code reads it: if it can tell how the old one did it, write it again.

Add the kind to the spec with the `write-spec` skill, and make a ticket with `split-work` that says: *First list every
place in our code where this kind can happen. Then handle and test each of them, not only the example.*

## 7. Again, if it was worth it

Run the same cases again, with new ones for each kind found that the builders haven't seen: code can be made to pass the
cases it knows. Go another round only if this one found something serious of a kind not seen before, three at
most.

Then report the differences by what they mean for someone using it, worst first, with the counts and what wasn't
compared. Cases worth keeping become the new program's own tests, and say nothing of the old one.

---
Adapted from `portparity` (burhan-mujahid/portparity, MIT), `port-to-rust` (rewrite-rs/skills, BSD-3-Clause),
`clean-room` (whit3rabbit/clean-room-skill, MIT) and `sibling-sweep` (kajisho5/ffmpeg-skill, MIT). Step 3 also follows
arXiv 2611.23839, where 105 of the 109 faults that translators' own checks let through lay on inputs never tried, and
Anthropic's account of moving its Messages API to Rust.
