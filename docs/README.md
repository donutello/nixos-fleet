# docs

| What it is | Where it goes |
|---|---|
| A thing: a machine, a part, an address, a name, a measurement | the fleet's machines and names pages (`docs/hosts.md`, `docs/names.md` in a fleet's repo), or its `fleet.nix` when code reads it |
| A decision that shapes several files, and that none of them can show | an ADR in `decisions/` |
| The reason for one line, or for one file | a comment there |
| A value | the code, and nowhere else |
| How to do something by hand, and what a service keeps outside the configuration | the README beside it; the root README for installs and maintenance |
| How to write here: names and commands | [AGENTS.md](../AGENTS.md) |
| How the base and a fleet fit together | [ARCHITECTURE.md](../ARCHITECTURE.md) |

To place a piece, ask: **who breaks it, and what are they looking at then?** Someone editing that line sees a comment. Someone
writing a new file sees no line at all, so they need an ADR. Nobody breaks a graphics card.

**General pages name no machine, person, address or number.** Those stand once: in a fleet's code, or in its pages
about its machines; the base names none at all, not even in its code (ADR-0001). A general page that named one would be
wrong after a rename, and nobody would know. The `general` gate fails on the name of a machine, a person or a domain.

Write what is and why. Something learned the hard way is written as the rule it taught, with no date or story.

## Comments

A line gets a comment only where its reader would ask why: one or two plain sentences directly above it, standing on
their own. They may end with `see ADR-NNNN` or a `docs/` page. A restatement of what the code says is not a comment.

Two kinds of line are marked so they can be found again:

- `pinned:` on a version the lock doesn't move, with the place that lists newer ones ([ADR-0010](decisions/ADR-0010-versions-from-the-lock.md)).
- `tuned:` on a value set for today's hardware (a fan duty, a memory size, a card's limit), naming the part it suits, so
  that swapping the part finds every line it touches: `git grep -n 'tuned:'`.

## Order

Two writers with the same content put it in the same order, and a reader knows where to look without scanning.
`nix fmt` sorts nothing, so the writer does.

- **Named equals are sorted:** hosts, sites, people, networks, packages, ports, inputs, files, and the rows of a table
  whose first column names them. Hosts, sites and people go in the fleet's order, as its machines page gives it;
  numbers and addresses by value; other names alphabetically, ignoring case and a leading "a" or "the".
- **Other items go in a stated order, what others rest on first.** Steps go in the order they are done, and a ranked
  list by rank. A list or table that sums up a page follows the page's sections, even where its items have names. A
  list whose order changes what it does (a search path, a chain of firewall rules) keeps the order that works, and a
  comment says so.
- **Things of one kind are described in the same order:** every machine's parts, every page made from one template.
- **A Nix file** reads: its arguments (sorted, `...` last), `let`, `imports`, `options`, `config`. A `let` binding
  comes before any that uses it, and otherwise in the order the body first uses them. `imports` follow the levels,
  widest first ([ADR-0002](decisions/ADR-0002-levels.md)), and are sorted within a level.
- **Inside a set,** attributes are sorted by their path, `enable` first. Nothing else groups them: lines that need a
  group of their own get a file of their own.
- **Other languages** follow their own convention where one exists (PEP 8, and ruff's import order, for Python), and
  these rules where none does.

## Decisions

- [ADR-0001](decisions/ADR-0001-base-and-fleets.md): a general base, and each fleet in its own repo on it
- [ADR-0002](decisions/ADR-0002-levels.md): a line lives at the widest level where it is true
- [ADR-0003](decisions/ADR-0003-import-is-enable.md): importing a module switches it on
- [ADR-0004](decisions/ADR-0004-module-names.md): a module is named for what it is
- [ADR-0005](decisions/ADR-0005-programs-in-own-repos.md): a program lives in its own repo
- [ADR-0006](decisions/ADR-0006-routers-are-hosts.md): a site's router is a host
- [ADR-0007](decisions/ADR-0007-main-is-production.md): main is production
- [ADR-0008](decisions/ADR-0008-tested-on-the-machines.md): a configuration is tested on its machines
- [ADR-0009](decisions/ADR-0009-a-switch-never-cuts-work.md): a switch never cuts running work
- [ADR-0010](decisions/ADR-0010-versions-from-the-lock.md): versions come from the lock
- [ADR-0011](decisions/ADR-0011-a-branch-per-release.md): a base branch for each NixOS release
- [ADR-0012](decisions/ADR-0012-placement.md): hardware decides which server runs a service
- [ADR-0013](decisions/ADR-0013-hardware-can-be-out.md): a machine runs on without a part
- [ADR-0014](decisions/ADR-0014-isolation.md): a service gets the lightest isolation that runs it
- [ADR-0015](decisions/ADR-0015-web-through-nginx.md): nginx is the only door for the web
- [ADR-0016](decisions/ADR-0016-one-domain.md): a service's name doesn't say where it runs
- [ADR-0017](decisions/ADR-0017-one-sign-in.md): people sign in once, through Kanidm
- [ADR-0018](decisions/ADR-0018-sites-own-sockets.md): a hosted site is reached only through its own sockets
- [ADR-0019](decisions/ADR-0019-one-database-server.md): one PostgreSQL per machine
- [ADR-0020](decisions/ADR-0020-settings-in-the-configuration.md): settings live in the configuration
- [ADR-0021](decisions/ADR-0021-agenix.md): secrets are agenix files
- [ADR-0022](decisions/ADR-0022-people-hear-in-chat.md): the fleet speaks to people in chat
- [ADR-0023](decisions/ADR-0023-agent-access.md): agents don't hold people's keys
- [ADR-0024](decisions/ADR-0024-one-command-keys.md): one machine acts on another only through a fixed command
- [ADR-0025](decisions/ADR-0025-local-tool-servers.md): tool servers listen on no network
- [ADR-0026](decisions/ADR-0026-models-by-role.md): code asks for a role, not a model
- [ADR-0027](decisions/ADR-0027-background-work-yields.md): background calls to the main model give way
- [ADR-0028](decisions/ADR-0028-site-stack.md): every site is built the same way
- [ADR-0029](decisions/ADR-0029-state.md): state is declared or deleted
- [ADR-0030](decisions/ADR-0030-offline.md): no service needs the outside to run
- [ADR-0031](decisions/ADR-0031-bcachefs.md): every file system is bcachefs
- [ADR-0032](decisions/ADR-0032-disk-encryption.md): a disk is encrypted where its site isn't ours

## Adding an ADR

Copy [the template](decisions/template.md), take the next number, name the file `ADR-NNNN-a-few-words.md` and add it above. It is
neutral: it quotes nobody, names no session, and every fact in it can be checked. It says why one way was chosen, not what the
configuration holds today. Before it is proposed, every line passes five checks:

- **It stands alone where it can.** A line that leans on another ADR is reworded so it doesn't, or moved into that ADR
  when it is that ADR's choice. A line that truly rests on another names it, as `(ADR-NNNN)`, and never repeats its words:
  when that one is superseded, the `decisions` gate finds every line it reaches.
- **It holds for everything it covers,** the smallest and the most unusual included. One that is an exception says so in a
  comment in its own file, and the ADR doesn't list it.
- **It is a choice, not a setting.** It says which way was taken and why; the values that way is set up with are the code's.
- **A consequence is caused by the choice:** it would not hold had a rejected option been taken.
- **It names no example of today:** a kind of thing, never the one in use now, so swapping it needs no new ADR.

An accepted ADR isn't edited. A decision that changes gets a new ADR, and the old one's status becomes `superseded by ADR-NNNN`,
which is all that changes in it.
