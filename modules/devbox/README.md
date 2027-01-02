# Devboxes

A devbox is a persistent NixOS container on its importing host, one for each person in `fleet.people`. It holds that
person's projects, agent sessions and tools, but no fleet administrator private key, server sudo password or approval
token. Agents look at servers through their separate login, which changes nothing; changes go through the approval
service.

The host assigns every box's addresses, SSH port, memory limit, UID and storage roots through `homelab.devbox.boxes`.
Read those values in the fleet's host configuration rather than assuming another fleet's assignments. In this
runbook, uppercase names such as `PERSON`, `HOST`, `HOST_ADDRESS`, `PORT` and `FORGE_HOST` denote values substituted
for the person and host concerned.

CPU is shared by weight rather than capped: a busy box can use idle cores, busy boxes split them evenly, and host
services retain their larger share. The memory limit includes the box's memory-backed `/tmp`. Boxes have no user
namespace, so container UIDs deliberately match host UIDs. Root inside a box is not isolation from the host kernel.

## Log in

Use your own SSH key. Password and root login are disabled, and no private fleet key belongs on a box:

```sh
ssh -p PORT PERSON@HOST_ADDRESS
```

Use the host's public address from outside, or a LAN or VPN address that your machine can route to. There is no
preconfigured SSH `Host` alias. The assigned port selects the box; inside it, sshd accepts only its owner.

VS Code Remote SSH uses the same login. Its downloaded server runs through `nix-ld`, and SSH agent forwarding and TCP
forwarding are enabled for the client/server connection. Keep the private key on your workstation.

Set `remote.SSH.reconnectionGraceTime` to `600` in your own VS Code settings, on every client from which you connect.
A window that drops without closing, such as when a laptop sleeps or its network changes, then lets go of its
extensions and terminals after 10 minutes rather than the server's default of 3 hours. A window closed normally lets
go at once. The server takes this time from the window that starts it, so nothing on the box can set it for you. Agent
sessions live in t3code, so a dropped VS Code window does not need to retain their working memory.

Your user units (`systemd-run --user`, enabled user services) start with the box and keep running after your last
login ends: the box's account lingers.

A host configuration switch deliberately leaves running boxes alone. A merged box change therefore takes effect only
at the box's next restart.

## Start a project

### Create a workspace

Projects live at `/workspace/<area>/<project>/<repo>`. Every folder name uses lowercase letters, digits and single
dashes, and a repository folder carries its remote's name. Keep a name once given: renaming it also invalidates agent
history and trust associated with that folder.

Create a workspace and its first repository with:

```sh
project create AREA/PROJECT REPOSITORY
```

A path without a leading `/` is under the box's `/workspace`, wherever the command is typed. It also allows the
workspace's environment and adds it to T3 Code; if either fails it says which command to run.

The workspace is a gateway, never a Git repository. It holds the repository one level down, the development
environment under `nix/`, agent configuration, tickets and worktrees. Its flake belongs at `nix/flake.nix`, not at the
workspace root, so evaluation does not copy the whole workspace into the Nix store.

A workspace can instead contain other workspaces, such as a group of related courses or projects:

```sh
project create --workspaces AREA/GROUP
project create AREA/GROUP/PROJECT REPOSITORY
```

The outer workspace's assembled `AGENTS.md` lists each inner workspace. Read an inner workspace's `AGENTS.md` before
working there.

The module's source templates define `minimal`, `node`, `python`, `python-cuda`, `rust` and `project` environments,
plus `full` and `small` forms of the `site-app` application. `project create` makes the `project` layout, or a site's
with `--template site-app` or `--template site-app-small`. The language environments go into any folder with
`nix flake init -t templates#python`. `project convert` gives a workspace from before this layout its files.

In a repository already created from either `site-app` form, the recurring development commands are:

```sh
bash scripts/bootstrap
bash scripts/check
bash scripts/develop
```

The full form provides FastAPI, Svelte 5 with TypeScript, Vite, PostgreSQL, generated API types and server-sent
events. The small form provides one HTML page and a standard-library Python server. Development uses a disposable
database and keeps dependency directories out of the published tree. Publish either form with:

```sh
bash scripts/push
```

### Add packages

A folder is an environment. Add system and language tools to that project's flake, not to the box:

- In a language project, edit its root `flake.nix`.
- In a workspace, edit `nix/flake.nix`.
- Find package names with `nix search nixpkgs TERM`.
- After editing, run a command through the new environment with `direnv exec . COMMAND`. Your current shell still has
  the environment from before the edit.
- Do not use `nix-env -i`, and do not install another system-wide package manager.

Python libraries belong in the project's `.venv`, not in `flake.nix`:

```sh
uv venv
uv pip install PACKAGE
```

A project with a `pyproject.toml` can use its own `uv sync` procedure. Never run `pip install` outside a virtual
environment. Keep credentials in git-ignored environment files: a flake and files copied into the Nix store are not
secret storage.

Builds use the host's Nix daemon and store. If a command unexpectedly starts a long local source build, stop it and
find a prebuilt route instead of letting it occupy the box. Vendor tools that install themselves, including the VS
Code server, run through `nix-ld`.

### Refresh the project rules and tools

The workspace `.envrc` and the shell's directory-change hook run `project refresh`. It:

- links `.agents/me.md` to your personal `~/.agents/me.md`;
- links the shared skills into `.agents/skills/`, with `.claude/skills` pointing there;
- enables Git's relative worktree links and repairs existing worktree administrative paths;
- translates `.agents/mcp.json` into Claude Code, Codex and opencode configuration; and
- rebuilds the workspace's read-only `AGENTS.md`.

The assembled instructions contain, in order, the general working rules, the box rules, your personal file, the
workspace's `.agents/workspace.md`, any inner-workspace index, and each repository's `AGENTS.md`. Edit the source
files, never the assembled file. Check a workspace with:

```sh
project check
```

A repository holds its own instructions, documentation and skills. It does not carry `.envrc`, generated agent
configuration, MCP selection or box state. There is one copy of each convention: instructions in `AGENTS.md`, never
`CLAUDE.md`; skills in `.agents/skills/`; MCP selection in `.agents/mcp.json`.

The tool servers have these box defaults:

| Server | What it does | Default |
|---|---|---|
| `drive-browser` | Drives the box's controlled Chrome for screenshots, console output and network evidence | On |
| `find-passages` | Finds relevant passages in named files, with an optional slower model-read tier | On |
| `inbox` | Provides the fleet agent's private message store | Never available for project selection on a box |
| `look-at-pictures` | Provides `look`, the main language model's answer about a picture or clip | On |
| `look-at-servers` | Runs any command on one of the fleet's servers where nothing can be changed, or, once you approve it in chat, a line as root | On |
| `look-at-video` | Asks the fleet's main language model about video clips | Off |
| `look-up-nixos` | Looks up NixOS options, packages and versions before an agent writes Nix | On |
| `make-pictures` | Generates or edits pictures with the compute-card tools | Off |
| `propose-changes` | Reads GitHub and the forge, pushes branches, opens pull requests, and asks you in chat to merge them | On |
| `search-code` | Keeps a graph of a codebase's symbols, calls and routes | Off; enable it per project |
| `search-web` | Answers a question from web research and returns supporting passages | On |
| `transcribe-recordings` | Converts speech to text with the compute-card tools | Off |
| `use-nextcloud` | Works with the person's files, calendar and Collectives pages as that person, limited to the apps the project names | Off; enable it and its required apps per project |
| `use-trilium` | Works with the person's notebook | Off |
| `use-vikunja` | Works with the person's plans through their bot account | Off; a repository linked to a plans project enables it |
| claude-mem's search | Searches notes from earlier agent sessions | On |

To change the MCP selection, map server names to `true` or `false` in `.agents/mcp.json`. Omitted servers keep their
box defaults. Then run:

```sh
project refresh
```

Restart the agent to reconnect its tool servers. Files written by a tool server stay inside the project and never
overwrite an existing file.

When correcting an agent, add one concrete line to the appropriate file's final `## Learnings` list and say where it
went:

- A lesson that would make sense in a stranger's clone belongs in that repository's `AGENTS.md`.
- A lesson about this box, workspace or workflow belongs in `.agents/workspace.md`.
- A lesson about you in every project belongs in `~/.agents/me.md`. Your box only reads that file; it changes through
  the approved commands described under [Approvals](#approvals).

### Where agents may write

Claude Code and Codex run unrestricted and never ask: they can write wherever you can. The rules tell them to keep a
session's work in the folder it started in and in `/tmp`, unless the task names another place.

opencode is walled in: it reads and writes nothing outside its folder and does not ask for exceptions. A file or command
outside that folder is refused immediately, without a request to the person. Give work needing wider access to another
agent rather than trying to evade the refusal.

Claude Code's output style is each person's own choice, set as `claudeCodeOutputStyle` in that person's
`fleet.people` entry. On the box, a per-user service writes only `outputStyle` into that person's own
`~/.claude/settings.json`; an absent or `null` value removes the key and selects Claude Code's default. It is never
written into managed settings, and the person's other settings are left alone. The same `agent-programs` module
provides this per-user behaviour on desktops that import it. All three agents use the same assembled rules and
project conventions.

`/tmp` is memory-backed, counts against the box's memory limit and is emptied by a box restart. `/etc/devbox/memory-max` holds that
limit inside the box, where `free` and the cgroup show the host's memory.

### Session memory and handing work off

Claude Code's and Codex's own memories are off. claude-mem supplies the shared, searchable session memory in
`~/.claude-mem/claude-mem.db`. Its note-taker is the fleet's main language model, running below the agents' own
requests, so no paid model is needed for notes. Agents search the memory only when they ask: observations, summaries
and file context are not injected into session starts, prompts or file reads.

Use `delegate`, as the `hand-off-task` skill says, for every handoff to another agent. An agent uses its built-in subagents
only when its person says so. Managed configuration that a project cannot override decides what there is:

- Claude Code denies both `Agent` and the older `Task` tool, unless its person's `fleet.people` entry sets
  `claudeCodeSubagents = true;`.
- Codex's own multi-agent features are on.
- opencode denies its `task` tool.

A delegated task is one small, checkable piece. Write its brief once and whole: the goal, files it may touch, required
result and shape, exclusions, the command that checks it, and an example when the shape is new. Design choices,
questions of taste and work no command can check remain with the caller. A delegated task cannot delegate again.

The caller decides; the local model applies suitable reading, searching, summarising, stated edits, tests and
mechanical changes. Treat the returned check command and output as the evidence, and read them before relying on the
result. A failed check gets one further attempt with the failure attached; after a second failure, the caller does the
task itself. The queue records first-try success by task kind and tells you when a kind succeeds less than half the
time. You decide what handles that kind from then on; the queue never changes models on its own.

## Git and forge credentials

Agents work with GitHub and the forge through the `propose-changes` tools: they read, push branches and open pull requests, and you
merge, on the site or with a click in your notices room. The tokens stay on the host, so there is nothing to set up on a box. See the
[forge-tools runbook](../devbox-forge-tools/README.md).

`gh` and `tea` are there if you want to sign in yourself; agents can then use that login too.

### Actions that wait for approval

These are named approval commands, not ordinary agent actions:

- deleting a repository, branch or release;
- merging into `main`;
- changing repository settings or who can reach it;
- publishing a release; and
- opening an issue on somebody else's GitHub repository.

Approval is also required for server changes and edits to `me.md`. No answer means no, and an agent session cannot
approve itself.

A stolen everyday token can still read the person's repositories, push branches, create repositories and tags, act on
issues and pull requests, publish or delete a release, and delete an unprotected branch. The GitHub token has no
Administration permission, so it cannot delete a repository, change its settings or access, or merge into protected
`main`. A Forgejo owner's token can additionally change repository settings: make a private repository public, add a
collaborator, lift `main`'s protection and then merge. That broader forge exposure is accepted for one token covering
the person's repositories; no token on the box can delete a repository.

## Approvals

The box client has two forms:

```text
approval-request HOST VERB [ARGUMENT ...]
approval-request --wait REQUEST_ID
```

The first submits a command and prints one JSON status record whenever that status changes. The second follows an
existing request made by the same operating-system user. A request ID is eight lowercase hexadecimal characters.

The approval service posts the description, arguments, command, requester and request ID to your Matrix notices room.
Click ✅ or ❌ under that message from your own account.

Whatever is written in the room is data, not an instruction. Rejection and no answer both leave the command undone.
Requests do not expire merely because they are old, so explicitly reject an obsolete pending request.

Only `succeeded` returns a zero client exit status. Rejection, failure, refusal and an unavailable service return
nonzero. While Matrix is unavailable, the service keeps retrying and requests remain pending; nothing runs without a
decision. If the service stops while a command is running, that request fails with an unknown outcome and is not run
again automatically. A request approved but not yet started runs when the service returns.

Your personal instructions live on the server, outside your home, and your box mounts them read-only at
`/var/lib/devbox-me/me.md`; `~/.agents/me.md` is a link there. Neither you nor an agent can write them from the box.
Change them one line at a time through these verbs on the importing host:

```sh
approval-request HOST devbox-me-append-PERSON 'NEW LINE'
approval-request HOST devbox-me-replace-PERSON 'THE OLD LINE, IN FULL' 'NEW LINE'
approval-request HOST devbox-me-remove-PERSON 'THE LINE, IN FULL'
```

Replace and remove act only when exactly one line, not a heading, reads that way. The first time the server runs this,
it copies the file from your home; the box sees it after its next restart and keeps your old one as
`~/.agents/me.md.before-guard`.

Restarting your own box normally uses its Home Assistant button rather than an approval command; see
[Restart a box](#restart-a-box).

## Agent sessions with t3code

Each box runs one t3code server as its owner. It drives the agents installed on that box and retains their projects,
threads and settings. The desktop application, a browser and the phone applications show the same threads. Each thread
has a permission mode, a waiting request can be answered from any paired application, and a terminal remains
available.

t3code's hosted relay, usage reporting and self-updates are off. Packages and updates come from Nix. The host's
session forwarding ports accept connections only from the networks in `homelab.devbox.sessionSourceNetworks`; an empty
list leaves them closed. From outside those networks, use one of the two ways below. Pair devices only with your own
box.

### Connect from anywhere, without a VPN

Each needs setting up once per device. In your box:

| Device | Command in the box | What you get |
|---|---|---|
| Laptop or desktop with the t3code app | `sessions-connect laptop` | a link to paste into the app |
| Phone, or any browser | `sessions-connect phone` | a page to sign in to and a one-time link as a QR code |

On a laptop running the fleet's workstation profile, the [tunnel](../sessions-tunnel/README.md) then starts at login and
reconnects by itself, over SSH with the box key. Run the command again for each new machine.

The browser page is `https://sessions-PERSON.FLEET_DOMAIN`. It takes the same Kanidm sign-in as the browser page, so
whoever may open that one may open this one, and admits only PERSON. **Sign in first, then open the pairing link**: a
sign-in can drop the token from the link. The phone apps can't pass the sign-in, so on a phone use the browser.

A phone can install the page as an app from its browser's menu. For that the app's manifest and icons, and nothing
else, are served without the sign-in.

On a permitted network the direct server URL is:

```text
http://HOST_ADDRESS:SESSION_PORT
```

Use your assigned host-side session port and an address the paired device can route to from its permitted network.
There is no path or TLS on this direct listener. A loopback address reaches only the device opening it, and a
container's private address is not a client endpoint.

### Pair a device

While the server is running, log into your box and mint a fresh one-time link:

```sh
t3 pair
```

The link it prints names the box's own inner address, which no other device can reach. Name the direct address
instead:

```sh
t3 auth pairing create --base-url http://HOST_ADDRESS:SESSION_PORT
```

`sessions-connect phone` and `sessions-connect laptop` do this for those two. Use a new link for each device:

- **Desktop:** open the printed `t3code://pair` application link and confirm the server address, or paste the pairing
  URL under **Settings → Environments → Add environment**.
- **Browser:** open the direct pairing URL in a browser that can reach the server.
- **iOS or Android:** scan the QR code, or paste the pairing URL under **Settings → Environments → Add environment**.
  An IP address entered without a scheme means HTTP; include `https://` only for a server that actually uses HTTPS.

A startup pairing URL printed by `devbox-sessions.service` is for a new first client. Pairing authorises future
connections, so an already paired device does not need the original token to reconnect.

Without `--scope`, a pairing token receives every permission. To select permissions instead, repeat `--scope` for each
required scope; `t3 pair --help` lists them. To change an existing client's permissions, pair it again with a fresh
link carrying the required scopes. Pairing the same saved environment replaces its grant; reconnecting alone does not.

On a graphical host, **Settings → Sharing & access** creates pairing links and revokes client sessions. Revoking an
unused link prevents new pairings; revoking a device's session removes its existing access. On a headless box, use:

```sh
t3 auth session list
t3 auth session revoke SESSION_ID
t3 auth pairing list
t3 auth pairing revoke PAIRING_ID
```

`t3 auth --help` shows the remaining authentication commands, including creating pairing links and issuing sessions.
Treat pairing URLs, QR codes and authorization codes as passwords.

Threads, settings, keybindings, attachments, pairing grants and sessions live under `~/.t3/userdata`, principally in
`statev2.sqlite`, with `settings.json` and `keybindings.json` beside it. They survive a t3code restart, a box restart
and a host configuration switch because the home folder persists. Running agent processes do not survive a box
restart. None of this state is backed up against loss of the box.

## Tickets and concurrent work

Tickets are plain files in the workspace's `tickets/` folder, read and written with `tk`. They are the handoff between
sessions; do not create a second handoff document. A ticket contains:

- its status, priority, dependencies, current holder and the time it was taken;
- its goal and the spec parts it serves;
- **Touches**, the only files that session may edit;
- **Check**, the command that must pass when it is done; and
- **Notes**, one dated line from each session saying what it did, what remains and what failed.

When planned, the ticket records content fingerprints of its spec parts and **Touches**. The queue compares them
without a model before the ticket starts, at the start of its check and before its merge.

The workflow is:

1. Read the previous sessions' notes first. Take only a ticket whose dependencies are complete. An unknown or missing
   dependency is an error, not a ticket that is free to take.
2. Take one ticket under the queue's lock before editing anything. Renew the claim while the session lives. A claim not
   renewed for an hour becomes available again with a note.
3. Create the ticket's own branch, named after the ticket, from the branch into which the work will merge. Its checkout
   is a separate worktree under the workspace's `worktrees/` folder. Relative worktree links let the whole workspace
   move without breaking those checkouts.
4. Stay within **Touches**. Tickets whose file sets overlap do not run concurrently; the second waits until the first
   is merged.
5. If a served spec part changes, an unstarted ticket is planned again from the current part. A running ticket's next
   check fails with the diff and a request to plan again, and it cannot merge until that has happened.
6. If another merge changes its **Touches**, bring the ticket's branch up to date and plan it again. A running ticket
   learns this at its next check.
7. Append the dated note. **Done** requires **Check** to pass and the person or named reviewer to read the change.
8. Bring the branch up to date with its target and run **Check** again. Merge one ticket at a time under the merge
   lock, and run the whole project's checks after each merge.
9. Close the ticket and delete its branch and worktree. Keep its head—spec parts, fingerprints, **Touches** and
   **Check**—in `tickets/done/`. Summarise what was tried, what failed and why in the merge commit's message, then
   remove the notes file.

A later spec change or merge also causes a finished ticket's check to run against current code. If that check fails or
the spec moved, create a new ticket with the diff in its notes. Never reopen or edit the finished ticket.

`agentq` runs ready tickets under the box-wide queue, higher priority first and as many concurrently as resources
allow. Sessions ask for a role such as writer, checker or cheap reader, and the role mapping selects the model. The
queue accounts for remembered session memory use, each model endpoint's capacity and per-project weights. An
interrupted session is resumed rather than started over, and a model reply that breaks off midway is retried without
charging the task.

Hand-started agents follow the same ticket and queue rules. Read run progress from `agentq`, not from chat; Matrix is
used only when an action waits for its person.

## Use the compute card

Run every CUDA job through the shared lock:

```sh
gpu-run COMMAND [ARGUMENT ...]
```

`gpu-run` first asks the model switcher to unload the on-demand picture and speech models, then waits for the
exclusive card lock. The resident search model stays loaded and does not participate in the lock. Once every shared
holder has exited, the requested command replaces `gpu-run` and holds the lock until it exits or passes the descriptor
to descendants.

Keep the whole workload inside that one invocation; a health check or setup command does not protect a later unwrapped
process. A picture or speech request arriving during a job waits for its model server to obtain a shared hold. The
[compute-card lock runbook](../gpu-job-lock/README.md) explains the control socket, model locking and failure behaviour.

The lock is cooperative, not a permission boundary. Do not start a second CUDA workload outside it. After a crash there
is no stale state to clear: the kernel releases the lock when the last process holding its descriptor exits. If it
remains held, find and stop the surviving server or child. Never delete and recreate the lock file, since existing and
new callers would then lock different files.

If a card is absent when a box starts, the box starts without its device files. A box started in that state receives
the device files at its next restart after the card returns.

## Reverse tunnel

The tunnel lets a machine that can make outbound HTTPS offer SSH or other listeners to its owner's box. It can also
offer a SOCKS return route into the client's network. The server runs chisel with reverse forwarding and SOCKS enabled.
Each person's endpoint is `https://tunnel-PERSON.FLEET_DOMAIN`.

Authentication and permitted forwards are personal state in:

```text
~/.config/chisel-server/users.json
```

The directory is private to its owner. The tunnel starts by itself once the file exists. Its JSON
object has one entry per client:

- The key is `USER:PASSWORD`. A colon is mandatory.
- The value is an array of regular expressions matched against each requested remote address.
- Patterns are not anchored automatically. Anchor them with `^` and `$`, and escape literal dots. An unanchored
  expression can match a longer address.
- A normal remote is matched as `HOST:PORT`; a reverse listener as `R:LOCAL_INTERFACE:LOCAL_PORT`.
- The special address `socks` controls use of the box server's own SOCKS proxy.
- An empty expression matches everything, including SOCKS; do not use it for a narrowly scoped client.

For example, a client permitted to expose its local SSH listener on box loopback port 2222 needs an expression matching
exactly `R:127.0.0.1:2222`. A client offering the return SOCKS listener needs one matching its reverse listener, such
as `R:127.0.0.1:1080`. Grant `socks` separately only when that client may proxy through the box itself.

### Expose a client service to the box

Set `TUNNEL_URL` to your endpoint and run, for example:

```sh
chisel client --auth 'USER:PASSWORD' \
  "$TUNNEL_URL" \
  R:127.0.0.1:2222:localhost:22
```

This makes the client's SSH service reachable from that box at `127.0.0.1:2222`. Replace the remote and local ports
and destination as the registered forward requires; the authfile checks the listener, not just the credential.

### Offer the box a route back into the client

```sh
chisel client --auth 'USER:PASSWORD' \
  "$TUNNEL_URL" \
  R:socks
```

The box then listens on its default SOCKS address, `127.0.0.1:1080`, and connections terminate through the client's
SOCKS proxy. This differs from a remote named `socks` without `R:`, which exposes the box server's own SOCKS proxy to
the client.

The HTTPS endpoint passes through nginx with long-lived streaming and WebSockets enabled. Chisel's default 25-second
keepalive remains suitable; a proxy that strips Upgrade headers cannot carry it.

### Add, rotate or revoke a client

The box owner edits `users.json`. If the same client credential is also kept in an agenix secret, an admin updates that
secret as well. To rotate:

1. Generate an independent random token.
2. Add the new credential with only the required anchored forward expressions.
3. Update and verify the client.
4. Remove the old credential from both places.

Chisel reloads the authfile automatically, including editor replacements by rename. Reloads affect new connections and
new tunnels from connected clients; they do not interrupt established tunnels. Removing a credential therefore does not
replace firewall or session monitoring for an already established connection.

## The controlled browser

Open your own page and sign in through Kanidm:

```text
https://browser-PERSON.FLEET_DOMAIN/vnc.html?autoconnect=1&resize=scale
```

This is the Chrome instance shared by the agents' web-research and browser tools. Use it when a search route presents a
captcha or a page needs a person's interaction. Do not use it as a general-purpose personal browser, and do not expose
its debugging port: CDP listens only on box loopback.

Chrome uses the separate `~/.local/share/agent-browser` profile, with metrics reporting off. Its cookies, sessions,
history and other browser state survive a restart but are not backed up.

### Grant or revoke browser-page access

Each person has a Kanidm client of their own, `browser-PERSON`, for this page and for `sessions-PERSON`. Add them to it
once, on the sign-in host:

```sh
kanidm group add-members browser-PERSON-users PERSON
```

The proxy in front of the page also admits only the Kanidm name that equals the box's person, whatever the group says.
Removing someone from the group stops new sign-ins; an open session lasts up to seven days, or until
`devbox-browser-PERSON-sign-in.service` gets a new cookie key (delete its `cookie` state file and restart it).

The client's secret is `shared/kanidm-browser-PERSON.age`, a bare random value that the sign-in host and the boxes' host
both read.

## Publish and manage a site

The `site` command publishes an agent's page at `https://NAME.AGENT_SITES_DOMAIN`, using the separate domain in
`fleet.agentSites.domain`. Public sites also answer at their assigned agent-sites domain and port on the LAN. The sites
box, its PostgreSQL cluster and its SSH login are separate from the devbox. The [sites runbook](../devbox-sites/README.md)
covers the service and its state.

Use the `publish-site` skill and its design rules for the page. Copy `site.css` and `fonts/` into the published tree,
keep their relative positions and serve every runtime asset locally. A push accepts regular files and directories, not
symbolic links or special files. Keep secrets, dependency directories, development databases and local state out of
it.

### Register the box's sites key

Every box has its own sites key. The first `site` invocation creates an Ed25519 pair if needed:

```text
~/.local/state/site/id_ed25519
~/.local/state/site/id_ed25519.pub
```

The private key has no passphrase and never leaves the box. It authorises only the forced sites command as the sites
box's unprivileged `sites` user; it is not a fleet key and grants no general shell, sudo, forwarding or database
creation.

If SSH cannot authenticate, give the `.pub` file to an admin. The admin sets that public key as
`homelab.agentSites.pushKeys.PERSON` on the sites host, applies the configuration and activates it without restarting
the sites container:

```sh
sudo nixos-rebuild switch
sudo systemctl reload container@sites
```

Rotation replaces that person's public key after the new private key is ready. Revocation removes the attribute and
applies the same reload. Existing SSH connections are not terminated by removing a key, but the old key must fail on a
new connection. Verify an addition or rotation with `site list`.

### Choose a name and push

Always inspect the live register before choosing a name:

```sh
site list
```

It reads the sites box each time. It lists your sites' addresses, source folders, visibility, viewers, activity and end
times, plus every name taken by anybody's site or reserved by a fleet service. Never take a name in that list.

A static tree needs no launch command:

```sh
site push ./dist
```

The folder name is the default site name. Supply a name or application command when needed:

```sh
site push ./dist NAME
site push ./dist NAME --command 'python3 server.py'
```

An application must listen on the socket file `$SITE_SOCKET` (a network port is refused); its working directory is the
pushed tree. Without a custom command, the box serves static files with Python. A later push swaps in the new files as a
whole and replaces nothing else.

### Visibility and lifetime

A new site is private to its owner and ends one week after its last push. Set another lifetime or keep it explicitly:

```sh
site push ./dist --for 3d
site push ./dist --keep
```

A lifetime is a positive integer followed by `s`, `m`, `h`, `d` or `w`. `--for` and `--keep` are mutually exclusive.
Without either, a repush refreshes an expiring site's week, while a kept site remains kept.

Visibility, viewers and lifetime can be set at push time or changed later without pushing files again:

```sh
site set NAME --public
site set NAME --private --viewer ACCOUNT
site set NAME --for 12h
site set NAME --keep
```

Repeat `--viewer` to supply the complete replacement viewer list. A private site permits its owner and those viewers.
Check the resulting entry with `site list`.

All sites share the account pool at `login.AGENT_SITES_DOMAIN`. The `login` label is reserved and cannot become a site.
Each site has its own login and cookie, and nginx does not pass that cookie to the application. Naming somebody without
an account causes the sites-host service to create one and send a one-day credential-setup link to the site owner's
Matrix notices room. Forward that link privately. The new person sets a passkey, or a password and one-time code.
Removing a site does not remove the shared accounts.

### Database and kept files

A running application receives `PORT`, `SITE_PORT`, `DATABASE_URL`, `PGHOST`, `PGUSER`, `PGDATABASE`,
`SITE_DATA_DIR`, `SITE_NAME`, `SITE_OWNER`, `SITE_PUBLIC` and `SITE_VIEWERS`.

Its PostgreSQL database and login are named after the site and reach only that database over the sites box's local
socket. Use the application's own login for its writes. Keep durable uploaded files under `SITE_DATA_DIR`, not in the
pushed tree.

**A push does not replace or empty either the database or the kept files.** They outlive pushes and survive a box
restart or host switch. They disappear with the site.

Its owner can inspect an active site's database with:

```sh
site db NAME
```

This opens a read-only inspection role through the sites box. It is not the application's read-write login and cannot
create or drop databases. The command refuses another person's site, an inactive site or one already being removed.

### Pause, remove and trim

```sh
site give NAME
site rm NAME
```

`site give` stops the site and frees its port but retains its pushed files, kept files, database and register entry.
Its existing end time still applies. Pushing it again starts it with the same data.

`site rm` is final. It deletes the pushed and kept files, database and login, per-site user and unit, register entry,
nginx routes and account-provider site registration. Expiry has the same effect. Use `site list` regularly to see what
is up and trim sites with `site rm`. Before removal or expiry, copy anything valuable into a project or another durable
place.

## Pings

Pings are opt-in per session, never a global subscription and never something an agent enables for itself. Only after
you put that session into ping mode may it post to your Matrix notices room that it is waiting or ask a question it
needs answered. The same per-session choice turns pings off and selects whether the agent waits for the reply or keeps
working and collects the reply later.

Answer the question in t3code. Phone notification comes from Matrix; t3code's own hosted relay remains off.

Permission requests do not ping: Claude Code and Codex run without per-tool questions, while opencode's out-of-folder
requests are refused without asking. A t3code permission request simply waits unless the agent has a separate,
opted-in reason to ping. Server changes and risky forge actions use the approval protocol above, independently of a
session's ping mode.

## Restart a box

A nightly switch does not restart a devbox. It takes a changed configuration only when deliberately restarted or when
its host reboots. Do not restart boxes merely because an update ran.

Use your own restart button in your home's Home Assistant. A button operating from another home uses an SSH key
restricted to restarting that person's box and nothing else. Such a button cannot read box state, so it appears as a
plain switch rather than a state sensor.

A restart stops running agents and other processes, empties `/tmp` and starts the box services again. Home, workspace
and cold-storage files remain, as do t3code's saved threads and pairings. Resume work from the saved thread and the
ticket notes rather than assuming an interrupted process continued.

An admin on the importing host can inspect or restart a box with:

```sh
BOX=devbox-PERSON
sudo systemctl status "container@$BOX"
sudo journalctl -u "container@$BOX"
sudo systemctl restart "container@$BOX"
```

After a restart, the relevant in-box units are `devbox-display`, `devbox-vnc`, `devbox-novnc`, `devbox-browser`,
`devbox-sessions` and `devbox-tunnel`. Diagnosis that needs the person's files or application view is done through that
person's SSH login; the container does not offer password or root SSH.

## Troubleshooting

| Symptom | What to do |
|---|---|
| `direnv: error .envrc is blocked` | Read the file, then run `direnv allow` in that project. |
| A newly added tool is not found | Use `direnv exec . COMMAND`, or restart the agent so it inherits the refreshed environment. |
| Generated project files are stale | Run `project refresh`, then `project check`. Edit source instructions rather than the read-only `AGENTS.md`. |
| A standalone Git project says its new `flake.nix` path does not exist | Run `git add -N flake.nix`; a Git flake sees tracked and intent-to-add files. |
| `libcuda.so.1` cannot be opened | Use the `python-cuda` environment's shell hook so the matching host-driver library precedes the CUDA libraries. |
| `torch.cuda.is_available()` is false | Run `nvidia-smi` first. If that works, inspect `LD_LIBRARY_PATH`; do not install another driver in the box. |
| A GPU job waits | Another cooperating model or job holds the lock. Let `gpu-run` wait; do not delete the lock file or start outside it. |
| A merged devbox change has no effect | A switch deliberately leaves the box running. Restart it through its button when interrupting work is acceptable. |
| `/tmp` disappears or memory pressure follows large temporary files | `/tmp` is cleared on restart and counts toward the box's memory limit. Move durable or large cold data to the appropriate storage folder. |
| t3code cannot connect | Use your own assigned host port from a permitted network, confirm the saved endpoint is not loopback or a private container address, and pair the device. |
| A tunnel client is rejected | Check the exact `USER:PASSWORD` key and anchored remote expressions. Add `socks` or the reverse-SOCKS listener grant only for the direction actually used. |
| The browser tools hit a captcha | Open your own browser page and solve it yourself; the agent should wait rather than bypass it. |
| `site` cannot authenticate | Register that box's `~/.local/state/site/id_ed25519.pub` through the per-person sites key setting. Never substitute a fleet key. |
| A site name is refused | Run `site list` and choose a name absent from both the live sites and the reserved service names. |

## State, backup and replacement

**Devboxes are not backed up.** Their homes, workspaces, cold-storage folders, container roots, sessions, browser
profiles, agent memories, tickets and personal instruction files are all excluded. Redundant host storage can survive a
disk failure; it is not a backup and does not protect against deletion, corruption or loss of the box.

The in-box paths and their host backing are:

| State | In the box | Host location | After loss |
|---|---|---|---|
| Home | `/home/PERSON` | `/var/lib/devboxes/PERSON/home` by default | Recreate; nothing is restored from nightly backup |
| Workspaces | `/workspace` | `/var/lib/devboxes/PERSON/workspace` by default | Clone pushed repositories and recreate workspaces |
| Large, cold files | `/mnt/bulk` | `/mnt/bulk/devbox/PERSON` by default | Fetch or generate them again from their own sources |
| Container system root | The box's own `/` outside the bind mounts | `/var/lib/nixos-containers/devbox-PERSON` | Rebuilt from the configuration |
| Temporary files | `/tmp` | Memory | Empty at every restart |
| Approval socket and GPU lock | `/run/approval`, `/run/gpu-queue` by default | Runtime only | Recreated; no persistent contents |

The host storage roots for home, workspaces and cold files may be relocated for its disks without changing the paths
inside a box. `homelab.gpuLock` can similarly relocate the lock, whose containing directory is bind-mounted at the same
path in the box.

Important state within the home includes:

| Path | What it holds | Replacement |
|---|---|---|
| `~/.t3/userdata` | t3code projects, threads, settings, attachments, pairing grants and sessions | Pair every device again; old threads are not recovered |
| `~/.claude-mem/claude-mem.db` | Searchable notes from earlier agent work | Built again from later work |
| `~/.claude` | Claude Code settings, session history and plugins | Recreated from managed settings and later sessions |
| `~/.codex` | Codex configuration and session rollouts | Recreated from managed configuration and later sessions |
| `~/.local/share/opencode`, `~/.local/state/opencode`, `~/.config/opencode` | opencode sessions, logs, service state and local configuration | Recreated from managed configuration and later sessions |
| `~/.local/share/agent-browser` | The controlled browser's profile | A fresh browser profile; log in again where needed |
| `~/.local/state/site` | This box's sites push key | Generate a new pair and register its public half |
| `~/.config/chisel-server/users.json` | Tunnel credentials and forward restrictions | Recreate the entries and rotate client credentials |
| `~/.config/forge-tools`, `~/.config/gh`, `~/.config/tea` | Everyday forge credentials and client state | Revoke old tokens, issue replacements and log in again |
| `me/me.md` beside the box's home, on the server | Personal instructions shared by every workspace | Recreate it line by line; its loss is accepted |
| Other agent caches and indexes | Session-memory support data, code graphs and search caches | Rebuild them from the projects |

The container root also holds generated system files such as the box sshd's host keys. A replacement box can therefore
present a new SSH host key. Verify the replacement through an admin rather than blindly accepting or copying an
unverified key.

Pushed sites are also **not backed up**, including their register, pushed files, kept files and databases. The shared
sites account pool is separate and is backed up; it does not contain a site's contents. After loss of the sites box:

1. Restore the shared account pool separately if it was also lost.
2. Deploy an empty sites box.
3. Push each site again from its source and restore its visibility, viewers and lifetime.
4. Let the sites service recreate the database, login, user, route and site registration.

Lost site database contents and kept files are unrecoverable. A repush recreates the site, not its data, and its port
can change. Do not restore an old register or nginx map as a substitute for pushing the sites again.

### Replace a box

After an admin provides the new box:

1. Log in with your own SSH key and create the workspaces you need.
2. Clone your repositories from the forge or another copy you kept. Anything uncommitted, unpushed or only in tickets
   is gone.
3. Let each flake provide its tools and recreate Python environments with `uv`. Rebuild code-memory and search indexes.
4. Revoke credentials held by the lost box and issue replacement Forgejo and GitHub credentials. Do not copy a fleet
   private key or approval token onto the replacement.
5. Pair each t3code device with `t3 pair`. Saved sessions and threads from the old box do not return.
6. Run `site list` to generate a new sites key, have its public half registered, and recreate the tunnel's
   `users.json` with new client credentials. The browser page's sign-in is configured on the host and does not need to be
   recovered from the old box.
7. Recreate large cold files from their sources and repush any sites whose sources you still have.

There is no devbox restore procedure beyond these steps because there is no devbox backup to restore.
