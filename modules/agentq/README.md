# agentq

`agentq` runs a workspace's tickets as resumable agent sessions, admitting each session through `boxq`. Tickets and their notes are the workspace's handoff between sessions; do not keep a second handoff file.

The box's service discovers workspaces, merges approved tickets and starts ready ones. Routine progress is read with `agentq status`, not from chat. A notice is posted only when a person must act, such as reviewing a change, handling a failure or deciding what to do about a task kind with poor first-try results.

## Creating and reading tickets

Run `tk` from the workspace root and point it at the workspace's non-hidden ticket directory. Without `TICKETS_DIR`, `tk` looks for `.tickets/` instead.

```sh
TICKETS_DIR=tickets tk create "Short title" -t task -p 2
TICKETS_DIR=tickets tk dep <ticket-id> <dependency-id>
TICKETS_DIR=tickets tk show <ticket-id>
```

`tk create` prints the new ID and writes `tickets/<ticket-id>.md`. Creation flags can set the description, design, acceptance criteria, type, priority, assignee, external reference, parent and tags. `tk dep` and `tk undep` manage dependencies; `tk add-note` adds a note.

Edit the new file to supply the agentq fields below. Then record its target branches and planning fingerprints:

```sh
agentq --workspace "$PWD" replan <ticket-id>
```

Despite its name, `replan` is also the planning step for a new ticket. A ticket without planning fingerprints cannot start.

Useful reads are:

```sh
agentq status
agentq --workspace "$PWD" status
TICKETS_DIR=tickets tk ready
TICKETS_DIR=tickets tk blocked
TICKETS_DIR=tickets tk show <ticket-id>
```

`agentq status` is the authoritative queue view: it includes claims, failures, replan requirements, review state and dependency errors. `tk` reads only Markdown files directly in `tickets/`; it does not see the closed heads in `tickets/done/`, and its readiness calculation does not include agentq's claims, overlap rules or failure state.

Let agentq manage execution status. Using `tk start`, `tk close`, `tk reopen` or `tk status` on a queued ticket bypasses that state machine.

## Ticket format

A ticket is YAML frontmatter followed by Markdown. Ordinary fields remain compatible with `tk`; agentq's additional frontmatter values are JSON, which is also valid YAML. Agentq writes its own metadata into the same frontmatter.

The body contains:

- **Goal:** the complete brief. State the desired result, what to hand back and in what shape, what must be left alone, and an example when the requested shape is new.
- **Spec parts:** optional when `spec` is in frontmatter.
- **Touches:** optional when `touches` is in frontmatter.
- **Check:** required unless `check` is in frontmatter. A fenced shell block is the clearest form.
- **Notes:** a dated line from every session that works on the ticket: what it did, what remains and what failed. The next session reads this first.

A delegated ticket is one small, checkable piece: one edit or one finding, small enough for a handful of tool calls. A design choice, a question of taste or work no command can check remains with the caller. The caller decides; the delegated session applies that decision.

A question cut off by a restart goes on in its session, with the material as the session left it.

A question is withdrawn by removing its request from `agentq/questions/`: its worker stops the session, or leaves the
queue, and writes no result.

### Planning fields

| Field | Meaning |
|---|---|
| `id` | Assigned by `tk`; also the branch, worktree and run-directory name. |
| `status` | `open`, `in_progress` or `closed`. Agentq moves merged tickets to `tickets/done/`. |
| `deps` | Ticket IDs that must all be closed before this ticket can start. |
| `priority` | Integer from 0, highest, through 4, lowest; the default is 2. Ready tickets run by priority, then creation time and ID. |
| `created` | Creation timestamp, used to order tickets of equal priority. |
| `type` | The ordinary `tk` task type. |
| `kind` | Task category used for first-try statistics. If absent, `type` is used, then `task`. |
| `role` | Requested work role, such as writer, checker or cheap reader; the default is `writer`. Tickets name roles, never models. |
| `agent` | Optional explicit agent selection. Normally leave this unset so the workspace's role mapping applies. |
| `level` | Optional queue-level override. Otherwise priorities 0–1 map to `high`, 2 to `normal`, and 3–4 to `low`. |
| `spec` | List of served spec parts. Each entry is a workspace-relative path, optionally followed by `#Heading` to select one Markdown section. |
| `touches` | The only repository files the ticket may edit, as `repository:path` entries. This also determines which repositories receive worktrees. |
| `targets` | Object mapping repository names to target branches. Usually filled automatically during planning. |
| `check` | Shell command that must pass on the completed work. |
| `reviewer` | Optional reviewer who must approve the completed change. The workspace's configured person can also approve it. |

Spec and touch paths must be relative and may not contain `..`. A touch must name both its repository and path. One ticket can span several repositories.

`links`, `assignee`, `external-ref`, `parent` and `tags` retain their ordinary `tk` meanings. In particular, `assignee` is not an execution claim.

Claims, saved sessions, attempts, approvals, failure flags, merge state and fingerprint hashes are agentq-owned metadata. Do not edit them to make a ticket appear ready or approved.

### The Check

A Check is evidence, not a description of intended behaviour. It must exercise the ticket's actual result and exit successfully only when that result is complete.

With one repository, the command runs at that repository's ticket worktree. With several, it runs at the root containing their worktrees. The command receives:

- `AGENTQ_TICKET`: the ticket ID;
- `AGENTQ_TICKET_ROOT`: the ticket's worktree root;
- `AGENTQ_WORKSPACE`: the workspace path.

Its output is retained in `agentq/runs/<ticket-id>/check.log` while the ticket is active. A caller or reviewer reads the command and its output before relying on the result; “done” alone is not evidence.

## Workspace configuration

The optional `.agents/agentq.json` object supports:

- `targets`: default target branch per repository. Without an entry, planning uses the repository's current branch and verifies that it exists.
- `roleAgents`: role-to-agent selection. Model routing and endpoint admission remain queue configuration, outside ticket code.
- `checks`: whole-project shell commands run after each ticket merge.

Tickets live in the workspace, outside every repository, so branches never carry ticket state and ticket edits cannot conflict in a merge.

## Fingerprints and replanning

Planning records two sets of content hashes without using a model:

- `spec-hashes`: the selected contents of every served spec part;
- `touch-hashes`: every Touch's contents on its target branch, including an explicit record that a file was absent.

Agentq compares the plan with current content before starting, at the start of every Check and before merging.

| Change | Result |
|---|---|
| A served spec part changed before start | The ticket does not start and requires planning again. |
| A served spec part changed by a running ticket's Check or before merge | The Check fails with the spec diff and “the spec changed, plan again”; the ticket cannot merge until replanned. |
| A Touch changed on its target branch before start | The ticket requires planning again. |
| A Touch changed by a running ticket's Check or before merge | The ticket branch is brought up to date, then the ticket requires planning again. |
| A spec part no ticket serves changed | Nothing is replanned or rechecked. |

After reading the current spec, diff and target files, accept a new plan with:

```sh
agentq --workspace "$PWD" replan <ticket-id>
```

Replanning clears the saved session, review approval, failure and merge-block state, resets attempts and stamps fresh
fingerprints. It does not reopen or rewrite a closed ticket. `retry` refuses a ticket that is marked for replanning; a
plan that went stale without being marked is caught when the ticket next runs.

## Readiness, priorities and claims

A ticket is ready only when:

- it is open and is not failed or awaiting replanning;
- every dependency names an existing open or closed ticket and all of those dependencies are closed;
- none of its Touches overlaps a ticket already in progress.

A dependency on a missing ticket is reported as a dependency error and is never treated as satisfied. Correct the dependency or create the missing ticket.

Two tickets with overlapping Touches (the same path, or a folder and something in it) do not run concurrently; the later
one waits until the earlier work is merged. Non-overlapping tickets can run together, with higher priority first and as
many concurrent sessions as `boxq` grants.

One session holds a ticket at a time. Claiming is done under a lock before any edit, and the claim is renewed while the session lives. A claim not renewed for an hour expires:

- an unfinished ticket becomes open again, with a note, and retains its saved session and worktree for resumption;
- a ticket waiting for review or already approved keeps that state and merely loses its stale claim.

This prevents two live sessions from taking the same ticket while allowing a dead session's work to continue elsewhere.

## Execution and evidence

For each admitted ticket, agentq:

1. Resolves and verifies target branches and checks planning fingerprints.
2. Creates `worktrees/<ticket-id>/`, with a `agentq/<ticket-id>` branch in each involved repository, cut from its target. Git worktrees use relative paths.
3. Copies the ticket, served spec snapshots and repository path map into the worktree's private `.agentq/` directory.
4. Starts or resumes the selected agent through `boxq`'s granted model route. The session edits only the declared Touches.
   A session that finds a proper fix needs other files ends its answer with `NEEDS-FILES:`. The ticket then fails at
   once, without retries, and the note names the files: widen the Touches and `replan`, or do it yourself.
5. Commits what the session left to the ticket's branch and compares it with the Touches: a change elsewhere counts as a
   failed Check, without running it. Otherwise runs the Check and saves its output.

A ticket runs only once `agentq replan` has planned it; `agentq status` shows `planned`. A model reply that breaks off midway is retried without consuming a task attempt: that is an interrupted response, not a failed solution. Saved session IDs and the actual worktree allow interrupted work to continue without assuming that the last command completed.

A failed Check goes back to the same session twice, with its output, and then once to a new session that also reads the notes on what was tried. If the fourth Check fails, automatic execution stops and the caller does the task itself after inspecting the evidence. Every attempt leaves a note with its result and the session's own account.

A session that ends without an answer six times in a row, with growing pauses of up to eight minutes (longer if a rate
limit asks for it), stops the ticket and tells its person: its model is down or its launcher is broken.

Agentq also records, per task `kind`, whether the first attempt passed. Statistics are in `agentq/first-try.json`. When a kind's pass rate falls below half, its person is asked to decide what should handle that kind. Agentq never moves work to another model by itself.

## Review and merge

A passing ticket waits for review. Read its evidence and complete change before approving it:

```sh
agentq --workspace "$PWD" diff <ticket-id>
agentq --workspace "$PWD" approve <ticket-id>
```

To record an explicitly named reviewer:

```sh
agentq --workspace "$PWD" approve <ticket-id> --reviewer <reviewer-name>
```

Approval is accepted only while the ticket awaits review. If the ticket names a `reviewer`, approval must come from that reviewer or the workspace's configured person.

Merges are serialized under the workspace merge lock. For each approved ticket, agentq:

1. Checks both fingerprint sets again; any required replanning invalidates the approval.
2. Brings every ticket branch up to date with its target.
3. Runs the ticket Check again.
4. Merges each repository's branch into its target. The merge commit contains the goal, ticket ID and session notes, including what was tried, what failed and why.
5. Saves the resulting commits and hashes, then runs every configured whole-project check.
6. Moves a stripped head to `tickets/done/<ticket-id>.md`, preserving its identity, spec parts, fingerprints, Touches, Check and merge information. The notes themselves remain in the merge commit message.
7. Saves the closing spec snapshots in `agentq/spec-history/<ticket-id>/`, then removes the worktrees, ticket branches and active run logs.

Do not amend a ticket branch after approval. If its plan or implementation must change, replan it so that review happens again.

### Rechecking finished work

Closed heads are compared with current served spec parts and current target-branch Touches. A relevant change runs the old Check in detached worktrees on current code.

If the Check fails, or a served spec part moved, agentq creates a new re-check ticket containing the differences and current Check output. The finished ticket is never reopened or edited. A later file change whose Check still passes needs no new ticket; an irrelevant spec change triggers neither a Check nor a ticket.

## Recovery

| Situation | Recovery |
|---|---|
| Service or session interrupted | Leave the worktree and saved session in place. The service reclaims eligible work; an expired claim becomes available after an hour. |
| Last Check failed | Read `agentq status`, the ticket notes and `agentq/runs/<ticket-id>/check.log`. After inspecting and correcting the cause, use `agentq --workspace "$PWD" retry <ticket-id>`. |
| Spec or Touches drifted | Read the reported diff, bring the brief up to date and use `replan`, not `retry`. |
| Dependency is missing | Fix `deps` with `tk undep`, or create the dependency. Do not work around it by editing queue metadata. |
| Merge is blocked | Read `merge-blocked` in `agentq status` and the ticket notes. Repair the target checkout, rebase conflict, Check or whole-project failure, then use `retry`. |
| Whole-project checks failed after target refs moved | The merge commits and hashes are retained as `merged-pending`. Fix the project and use `retry`; agentq resumes with the whole-project checks rather than creating duplicate merges. |

A post-review implementation change requires a fresh plan and review, not merely `retry`.

## Loss of a box

**The devboxes are not backed up, and all ticket state dies with an un-backed-up box.** That includes open tickets, closed heads, notes, claims, saved sessions, run logs, first-try statistics, recheck state, spec snapshots and unpushed branches and worktrees. Review approvals that existed only in ticket state are lost too.

Repository work already committed and pushed elsewhere survives independently of the box.

Rebuild a lost workspace from its template, then write new tickets for work that is still needed and plan them against the current spec and repositories. Do not assume that an old approval, dependency, fingerprint or successful Check still applies. Without the closed heads and their history, automatic closed-ticket drift detection cannot know what the lost workspace had finished.

## Agent-driven rewrites

A rewrite is rethought from sourced facts, not copied from old code. Use tickets and their Checks to preserve the following six-stage workflow.

### 1. Record sourced facts

A reader is the only role that sees the old code. It records what the old implementation must do: behaviour, values, edge cases and hard-won lessons. Every fact carries its source—a file and line, or the decision it came from—and explains why it matters.

### 2. Research current options

For each choice exposed by the facts, research what would be built for that job today, using current documentation at the project's pins. Propose keeping, replacing or dropping each old choice, with the cost of doing so.

### 3. Obtain owner approval

The owner approves the new spec and the complete old-choice list before any implementation is written. Each row is marked:

- kept, with why;
- replaced, with its replacement;
- dropped.

An unclear fact goes back to the reader. It does not send the writer to the old source.

### 4. Write without old code

The writer receives the approved spec, sourced facts and its rows of the choice list. Its worktree contains no copy of the old code. This prevents the old structure from silently becoming the new design.

### 5. Transfer selected ideas

Once the new implementation exists, a separate session compares the working old code with it. It brings over only the old implementation's better ideas: an handled edge case, a simpler technique or a hard-won value.

Each transferred idea is written in the new code's style and structure and named with its origin. Do not paste old code or restore the old shape. An idea that would change the approved design is a question for the owner.

### 6. Compare behaviour and review independently

Before a part is done, compare old and new behaviour. For a Nix configuration, compare evaluated options, units, ports, users and files. Every difference must map to a kept, replaced or dropped row in the approved list; an unexplained difference is unfinished work.

The final reviewer is independent of the writer. They see only the change, the approved spec and the choice list—none of the writer's reasoning—and review last. The behavioural comparison belongs in the ticket's Check evidence wherever a command can express it.
