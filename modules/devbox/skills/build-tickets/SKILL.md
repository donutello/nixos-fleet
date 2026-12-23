---
name: build-tickets
description: Have a set of tickets built by separate sessions side by side, each reviewed before it is merged, and see the work through to something finished. Use when tickets exist and should be built, when a build stopped and needs someone to rule on it, or when a milestone is due.
---

# Build the tickets

The ticket runner does the running: it starts a session for each ticket, tests, has it reviewed and merges it. You do what
a program can't: check the plan, settle what gets stuck, and look at the whole at each milestone. You don't write a
ticket's code here; code you write yourself is code nobody reviewed.

If there are no tickets yet, load the `split-work` skill. For one small task, build it yourself: this is for more.

## 1. Before anything runs

- Run the split's check (`split-work`, step 6). It must pass.
- Read every ticket once, looking for two that contradict each other, a **Uses** no other ticket **Gives**, and a ticket
  that changes something another relies on without that one waiting for it. Such work merges cleanly and breaks together.
- **Look hardest at the tests.** They are the real gate: a reviewer, even a strong one, lets many wrong changes through.
  Would the Check fail on code that is nearly right? Fix the ticket now; later it costs a session each.
- **Group them into milestones:** each ends with something a person can use, after roughly five to ten tickets. Give each
  ticket its milestone as a tag. Risky work goes into the first.
- **Settle who rules** on stuck tickets and milestones: this session, a session of a bigger model, or the local one.
  Building is always the local model's work.

Show the person the milestones, one line each, and start when they agree.

## 2. What the runner does with each ticket

1. **Starts it** once everything it waits for is merged and no running ticket shares a file with it. It works in its own
   copy of the code and sees its ticket, the parts of the spec it cites and the decisions of the repositories it touches.
2. **Runs its Check,** which the session can't change.
3. **Has it reviewed** by a fresh session with the `review` skill: does it do what the ticket asks, no less and no more,
   and is it good code. It never sees the builder's reasons, only the change, the ticket and the Check's output. A ticket
   marked risky (security, losing data, things happening at once) gets a second reviewer, of a different model where its
   person allows one: two of the same model miss the same things.
4. **Sends it back** when the Check or the review fails, with the findings: twice to the same session, the third
   time to a fresh one, which reads what was tried. Then it is parked.
5. **Merges it,** one ticket at a time: brings it up to date, runs its Check again, then the project's own checks, which
   hold the tests of every ticket merged before it.

A builder that can't go on says what it lacks and is parked at once. Small findings that needn't stop a ticket are kept
for the milestone.

Don't wait and don't watch: end your turn. The runner calls when a milestone is due or when tickets that wait for a parked
one have nothing else to do. `agentq status` shows where things stand.

**Not in the runner yet:** starting reviewers, parking, and calling at a milestone. For now it does 1, 2 and 5. So until it can:

- `agentq status` shows which changes wait for a review. Have each reviewed with the `review` skill, then
  `agentq --workspace "$PWD" approve <ticket>`. To send one back, write the findings into its notes and `replan` it.
- A ticket shown as failed is a parked one.
- Begin a milestone yourself when the last of its tickets is merged.

## 3. A parked ticket

Read its notes, the last findings and the change (`agentq --workspace "$PWD" diff <ticket>`). Something has to change
before it runs again; the same try again gives the same result.

| What is wrong | What you do |
|---|---|
| It lacked something | Add it to the ticket, and `replan` it |
| It is too big | Split it |
| The ticket is wrong | Correct it and those that depend on it, and `replan` them |
| The reviewer is wrong | Approve it, with the reason in its notes |
| Right, but nothing depends on it | Approve it, and write a ticket for the rest |
| The spec is wrong or silent | Load the `write-spec` skill for the change; its person decides |
| It is beyond the builder | Give this ticket to a stronger model, if its person allows one |

**You rule; you don't wait.** Take the spec as the authority, decide, and write into the ticket's notes `Ruling:` what, why,
and what it costs if you are wrong. Ask the person first only for what can't be undone, what weakens security, what
reaches beyond this project, and when every way on is a guess.

## 4. A milestone

When its tickets are merged, and before the next one's results pile up on it:

1. **Use it.** Start the thing and do what a person would, the unhappy cases too. Tests of the pieces don't show that they
   fit together.
2. **Review the whole of it** with the `review` skill: everything merged since the last milestone, and the small findings
   and rulings kept so far.
3. **Compare it with the spec** with the `check-against-spec` skill.
4. **Fix once.** Turn what matters into tickets, findings about the same files into one. Check those fixes, not everything
   again. What is still open then is named to the person, not sent round again.

Tell the person in a few lines what works now and how to try it. The next milestone goes on meanwhile, unless this one
showed that the plan is wrong.

## 5. The end

It is finished when every ticket is merged or dropped by the person, the project's own checks pass, and the last
milestone is done. Then report:

- what they can do now, and how to try it;
- **every ruling** made for them, the costly ones first, each with what it costs if it was wrong;
- what is known and left, and what of the spec isn't built.

A ruling that isn't on that list was made behind their back.

---
Adapted from `subagent-driven-development` (obra/superpowers) and `implement-spec` (mattpocock/skills), both MIT.
