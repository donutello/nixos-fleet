---
name: review
description: Have a code change, a piece of code or a document read by fresh reviewers, on the local model or a stronger cloud one, whatever its size, and keep only findings that hold up. Use before merging, at a milestone, for a plan or spec that matters, or when someone asks for a review or a second opinion.
---

# Review

A review is a fresh reader looking for what is wrong. One who has seen the work being made reads what was meant instead
of what is there, so the reviewer is never the session that made it, and gets none of its reasons.

A review doesn't replace tests. Even strong reviewers pass many wrong changes; when a finding matters, turn it into a
test.

## 1. Settle what is reviewed

- **What:** a change (from which commit to which), some files, or a document. Pin it to a commit or a copy, so everyone
  reads the same text. An empty change ends here.
- **Against what:** the ticket or the spec, and the decisions of that repository. If nothing says what it should do,
  ask, or say in the report that this wasn't judged.
- **What to worry about:** three to six real questions about this very thing ("can two people get the same number?").
  They find more than "look for bugs".

## 2. Pick the reviewer

The local model, unless the person chose a cloud one or this project's rules name one for this kind of work.

**For a cloud model, show the cost first:** what is sent, how much of it, and the price. Then send one request that
holds everything the reviewer needs. A cloud session that opens files by itself pays for its whole history at every
step. Never send secrets or other people's data.

## 3. Cut it only if it is too big

Reviewers get much worse as the change grows, strong ones too. One reader takes the whole thing up to about 100 changed
lines on the local model, about 400 on a strong cloud one. Anything larger is cut:

- **by what belongs together,** a feature with its tests, never by line count;
- each part small enough to be read closely, with the names and types it shares with the others;
- **and one reader for the seams:** it gets every place where the parts meet and asks only whether they agree. Faults
  between two files are the ones each part's reader misses.

A document is cut by its sections, with one reader for whether they contradict each other.

Give each part to a fresh session with the `hand-off-task` skill. They don't see each other's findings.

## 4. The brief

> Read this [change] against [the ticket]. You may open any file; change nothing. Assume it has a fault and try to find
> it.
>
> 1. **Does it do what was asked?** What is missing, what was added that nobody asked for, what was misunderstood.
> 2. **Is it right?** [the questions] And: what happens with nothing, with too much, twice, at once, half-way, and for
>    someone who may not?
> 3. **Do its tests prove it?** Name a wrong version of the code that would still pass them.
> 4. **Will the next person understand it?** Only what would mislead them or cost them real work.
>
> For each finding: the file and line, quoted; the exact situation in which it goes wrong and what happens then; how to
> see it. **Serious** means that it does the wrong thing, loses or leaks data, or misses what was asked; everything else
> is **small**. No praise, no summary, no taste. At the end: what you didn't read or couldn't judge.

## 5. Keep what holds up

Reviewers also invent faults. Put findings about the same fault together, then for each serious one:

- run what it says, or write the test that fails because of it. That settles it;
- where that isn't possible, give it to a fresh session with only the finding and the code: *Show that this is wrong.
  Look for the place that already handles it. If it stands, say so.* It isn't told how the
  finding was made. One it can't settle is reported as uncertain, not dropped.

Whoever made the work can answer a finding with facts, not with intentions.

## 6. Report

Serious findings first, each with its situation in plain words, then the small ones in a line each, then **what wasn't
covered** and what was dropped and why. "Nothing found" is a result, and says what was looked at.

## 7. After the fixes

Look only at the fixes: is each finding really gone, and did the fix break something? Anything else seen on the way is
noted, not sent round. Three rounds at most, then the person or the session that rules decides about what is left.

---
Adapted from `code-review` (mattpocock/skills), `requesting-code-review` and `subagent-driven-development`
(obra/superpowers), all MIT.
