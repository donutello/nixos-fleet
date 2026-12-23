---
name: write-spec
description: Write down what will be built as numbered requirements that can each be tested, have fresh readers check it, and get it approved. Use after an idea is settled or an interview is done, to check a spec someone already has, or to change an approved one.
---

# Write the spec

The spec is what later sessions build from. They get it and the code, never the conversation, so what isn't in it will be
guessed. It says what the thing does and which choices are fixed, and leaves the rest to the builder.

## 1. Gather

Read what there is: `plans/<name>/` (the need, the chosen idea, the answers), a spec they already have, the code, the
decisions. Don't interview here. If something is open that would change what gets built, load the `interview-me` skill
and come back.

Check at its source every fact the design rests on: that a tool can do what is planned, a limit, a price, a format. What
you can't confirm is a question, not a fact.

An existing spec is checked the same way. Ask only where it is silent, contradicts itself or rests on something false.

## 2. Divide

If parts of it could be used or dropped on their own, it has more than one part. List them, one line each, with what each
needs from the others, and have that list agreed before writing. If two parts need each other, they are one part.

One part or a few go in `docs/spec.md`, a `##` section each. More go in `docs/spec/`, a file each, with a `README.md` that
holds only the goals and the list.

## 3. Write

Start with the goals in the person's words and order, who it is for, and what is left out on purpose. Then each part:

```markdown
## Signing up

What this part is for, in a sentence or two.

- **R1** A person signs up with an email address and a password of at least 12 characters.
- **R2** Signing up with an address already in use shows the same message as a new one, and mails its owner instead.
- **R3** Sending the form twice makes one account.

**Fixed:** the endpoint is `POST /api/accounts`; passwords are hashed with Argon2id.
**Left to the builder:** the layout of the form.
```

- **A requirement is one thing you can see from outside,** with its exact value: a person's view for a screen, the caller's
  for an interface. If you can't say how you'd test it, it isn't one yet.
- **Give the ordinary case, then what goes wrong:** empty, invalid, twice, at once, too slow, not allowed.
- **Numbers run through the whole spec and are never used again.** A new requirement takes the next number.
- **Fixed** holds only choices that were really made, by the person or by something it must work with. A choice between
  real alternatives that shapes several files also becomes a decision record, with the `record-decision` skill.
- Describe the finished thing. How it was arrived at, what was considered and what exists today stay out.
- Each fact stands once. A spec that repeats itself will contradict itself.

## 4. Have it read

Two fresh sessions, neither of which has seen the conversation or the other's report:

> **The builder** gets only the spec and the code it names. *You must plan and build this, and can't ask its author. List
> what you'd still have to guess where a wrong guess would matter, and why. Leave out wording and anything you can
> reasonably decide yourself. If nothing is left, say so.*

> **The witness** gets the spec, the person's answers and the decisions. *List what they asked for that is missing or
> changed, what is in the spec that nobody asked for, and where it contradicts itself or a decision. Quote both sides.*

Sort what comes back: **answered already** goes in; **small** you settle and list as your call; **theirs** goes to the
person in one message. If a part changed a lot, have it read once more. Then stop: endless reading finds only wording.

## 5. Get it approved

The person reads, comments on and approves the spec on the spec page, never in the session, also when they work alone.
Show there the goals, each part in a few lines with what they'll be able to do, what is left out, and every call you made
for them. Put the costly ones first. They approve the text as it stands; a part that changes afterwards needs its yes
again. Notes left on the page are answered there. *There is no spec page yet:* until there is, the spec stays a
draft, and you say so.

If there's no one to ask, end the spec with the list of choices you made.

## 6. Put it in place

Commit it to the repository that builds it. If several do, each gets the parts it builds. Then delete `plans/<name>/`,
unless they want to keep it: from here on the spec is the only source.

## When it changes

Change the spec itself, in place; git keeps the old one. A changed requirement keeps its number, a new one takes the
next. Have the changed parts read and approved like the first time, then split only those into tickets. If a part needs
rethinking and not just correcting, go back to the `rethink-idea` skill.

---
Adapted from `to-spec` (mattpocock/skills), the builder check in `brainstorming` (obra/superpowers), `write-product-spec`
(warpdotdev/common-skills) and `spec-driven-development` (addyosmani/agent-skills), all MIT.
