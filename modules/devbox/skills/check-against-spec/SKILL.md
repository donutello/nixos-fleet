---
name: check-against-spec
description: Check requirement by requirement whether the code does what the spec says, and find what the code does that no spec mentions. Use at a milestone, when a project is finished, when a spec and its code may have grown apart, or before relying on a spec someone else wrote.
---

# Check the code against the spec

The spec says what the thing does; the code decides. Every difference is work left to do or a line of the spec to
correct, and finding out which is the point.

This isn't a hunt for bugs: a fault neither mentions belongs to the `review` skill.

## 1. Choose the requirements

- **At a milestone:** those its tickets served, and those whose code has changed since they were last checked.
- **At the end, or when nobody knows how far they have grown apart:** all of them.

A spec without numbers gets them first (`split-work`, step 1).

## 2. Let the tests answer first

Each requirement's test is named in the ticket that built it. Run them all. A requirement without a test, or with one
that fails, goes to the top of the list. One whose test passes is still read: the test may prove less than the
requirement says.

## 3. One reader for each requirement

Give each requirement to a fresh session with the `hand-off-task` skill. Two or three that rest on the same few lines
can share one, never more. A session that checks thirty checks three and believes the rest, and its report doesn't show
which.

> Does the code do this? **R12:** *[the requirement, word for word]* [the part of the spec it stands in]
>
> Find where it is done and read it, with what it calls and who calls it. **A name proves nothing:** `checkLimit` may
> check another limit, or nothing. Follow every way through, not only the one that goes well.
>
> Before you say it is missing, look for it under other names, and list what you searched for and what came back. Then
> look whether its test would fail if the requirement weren't met.
>
> Answer with one word, and the file and line that show it:
> - **done:** you saw all of it; partly, implied or unclear is not done
> - **partly:** it holds here and not there; name where it doesn't
> - **against:** the code does something else
> - **more:** the code is stricter than the spec
> - **missing**
> - **unclear:** the requirement can't be checked as it is written
>
> Say what you couldn't find out. Judge only this requirement.

## 4. Doubt every difference

Each answer but "done" goes to two fresh sessions: one reads the code again (*is it handled somewhere the first didn't
look?*), one reads the spec again (*does it really ask for this, or does another place limit it?*). If either shows the
difference isn't there, it is dropped, with its reason in the report.

## 5. Look the other way

The readers follow the spec, so they can't see what it leaves out. Have one session list everything the code offers:
pages, commands, addresses, scheduled jobs, settings, stored data. What no requirement covers is **unasked**.

## 6. Settle each difference

| Found | What happens |
|---|---|
| missing, partly | A ticket, with the `split-work` skill |
| against | Is the code wrong, or the spec? If the spec doesn't settle it, its person does |
| more, unasked | Its person chooses: into the spec, or out of the code |
| unclear | The requirement is rewritten with the `write-spec` skill |

Never change the spec to match the code without asking: that turns a fault into a rule.

Report the differences by what they mean for someone using it, worst first, with what wasn't checked. Keep each answer
with the commit it was true for in `spec-check/` in the workspace, so the next check reads only what has changed.

---
The approach follows `spec-to-code-compliance` (trailofbits/skills) and `converge` (github/spec-kit), in our own words.
