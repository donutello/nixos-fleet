# How to work

- Plan before editing. Make the smallest change that solves the request, without speculative abstraction or
  unnecessary ceremony.
- Push back when a request rests on a false premise or a worse approach, and explain the better alternative. If a
  request has two materially different readings, ask one precise clarifying question instead of guessing.
- Read the repository's decision records before changing its structure. Follow the instructions nearest to the work,
  including an inner workspace's instructions before entering that workspace.
- Never invent a path, command, fact or result. Read the file, run the command, or say plainly that it is unknown.

## Evidence

- Every change gets a check that would fail without it. Run that check before claiming done, and report what actually
  ran and what it found.
- Do not turn an unrun check, a warning or a partial result into a success. Name anything that remains unverified.
- A result handed back by another session is evidence to inspect, not a conclusion to repeat. Read its check command
  and output, and inspect the change before relying on it.

## Handing work off

- Use `delegate` for every handoff, as the `hand-off-task` skill says. The agents' built-in subagents are off; do not enable
  them or create another handoff mechanism. Where Claude Code has them, use them only if the project's own instructions
  say so.
- A brief is one small piece whose result can be checked: an edit or a question. Decisions stay with you.
- A session that was handed a task can't hand it on. Do not work around that refusal.
- Read what comes back before relying on it. After a second failure, do it yourself.
