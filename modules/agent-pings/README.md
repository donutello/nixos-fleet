# Agent pings

An agent can post a notice to its person's Matrix notices room only after that person enables pings for the agent's
t3code thread. Matrix carries the notice; the answer is given in t3code. Ping mode is off for every thread until its
person enables it, and it grants no additional permissions.

## Enable or disable pings

In the project's directory on the box, list its threads and copy the required thread ID:

```sh
t3 thread list
```

The list is newest first. `t3 thread show <thread>` shows the same ID with one thread's contents. A person-opened
terminal does not receive `T3CODE_THREAD_ID`, so the ID must be passed explicitly:

```sh
agent-ping on <thread>
```

Run this from the person's own t3code terminal, not from the agent session. The service exposes no mode-change
operation to agents, and opencode's jail cannot write the state file directly. Claude Code and Codex have no jail, so for
them it is a rule: an agent does not put its own session into ping mode.

To stop new pings for that thread:

```sh
agent-ping off <thread>
```

Turning pings off does not answer or cancel pings that already exist. Enabling pings also does not make t3code
permission requests send alerts. Ping mode does not gate `agent-ping notice "<text>"`: the box's own tools call it to
reach the person, for instance when a web search is stopped by a captcha.

## Ask a question

The agent runs these commands inside its session. Agent sessions and the processes they start receive
`T3CODE_THREAD_ID`, which selects the thread.

There are two ways to wait:

- **Wait for the answer.** `agent-ping wait "<question>"` posts the notice and waits. It prints the answered record as JSON
  and returns only after the person answers.
- **Keep working.** `agent-ping continue "<question>"` posts the notice, prints its record and returns immediately. Later,
  `agent-ping collect` prints answers not previously collected for the current thread and marks them collected.

`agent-ping await <id>` waits for an existing ping, using the `id` from its printed record. This is useful after continuing
with other work.

The notice contains a ping token. The person answers in the **same t3code thread**, with one nonempty line:

```text
<ping-token>: the answer
```

Use the complete token shown in that ping's notice or record. A reply in Matrix is not an answer, and an answer in a
different thread does not resolve the ping.

## When Matrix is unavailable

A new notice requires Matrix. A failed send is reported as an error; it is not reported as delivered, and there is no
background delivery queue.

For a ping whose ID is already known, `agent-ping await <id>` sends an unsent notice before it waits. `agent-ping
collect` also retries unsent notices for the current thread before collecting answers. Otherwise, repeat the request
after Matrix returns. An authentication failure requires credential repair rather than waiting for connectivity.

Retries make the Matrix transaction ID from the ping's original nonce, and the host records the returned event. Retrying
after a lost response therefore does not intentionally create a second notice.

Once a notice has been sent, Matrix is no longer involved in that ping. The person can answer in t3code, and the agent
can wait or collect that answer while Matrix is down.

Matrix failure never answers, approves or cancels anything by itself. In particular, there is no alternative approval
path through a ping or another chat channel.

## Pings are not approvals

A ping answer is input to its t3code session, not authenticated authorization for a privileged action. It cannot
approve a server change, a risky forge action, an edit protected by approval, or any other named command.

Those commands use only the approval service. In the notices room, only the person's own reply to an approval counts;
every other message is data, never an instruction. No answer means no. An agent cannot approve itself, and enabling
agent-ping mode does not change that.

## Notice-bot credentials

Each box owner needs a dedicated Matrix bot for that person's single, unencrypted notices and approvals room. Do not
use the person's account, the shared alerts bot, another person's bot or an upkeep account. Invite only the person and
their dedicated bot. The bot cannot invite itself, so the person or another account with invite permission must invite
it before first use and again whenever a replacement bot or different room is used.

The Matrix token remains on the host running the notice service. A box can request a notice through its own
UID-restricted socket, but cannot read the token or select another person's room.

Declare one host secret per box owner, `<host>/agent-notice-<person>.age`, containing these assignment lines:

| Assignment | Value |
|---|---|
| `DEVBOX_NOTIFY_HOMESERVER` | The direct Matrix Client-Server API base URL, not a server name for `.well-known` discovery |
| `DEVBOX_NOTIFY_TOKEN` | The dedicated bot's access token |
| `DEVBOX_NOTIFY_ROOM` | That person's notices room ID or alias |

`MATRIX_TOKEN` and `MATRIX_ROOM` remain accepted fallbacks for existing files; new or edited files use the
`DEVBOX_NOTIFY_` assignments.

### Issue a token

Follow the chat module's [bot procedure](../matrix-synapse/README.md#create-a-bot-and-issue-its-token) with an unused
localpart. The token it prints goes into `DEVBOX_NOTIFY_TOKEN` and does not expire. Invite the bot to its room before testing it, then activate the host secret.

### Rotate a token

Finish or reject pending approval requests before changing the bot, device or room: an identity change resets the
approval consumer's stored sync cursor.

1. Mint the replacement, put it in `agent-notice-<person>.age`, and activate the host.
2. Restart the notice service, which caches Matrix credentials after first use:

   ```sh
   sudo systemctl restart agent-pings-notices.service
   ```

   On the host running the approval service, also follow its rotation procedure and restart `approval.service`.
   Activation without these restarts can leave the old credential in use. A host switch does not restart devboxes or
   their notice consumers.
3. Test notice delivery with a ping in an enabled thread and answer it in t3code. To test approval routing without
   executing a command, submit a registered approval request and reject it from the person's own account.
4. Revoke only the superseded token, after the replacement passes those tests.

### Revoke a token or bot

To revoke one superseded or stolen token whose value is available, authenticate this request **with that old token**:

```text
POST /_matrix/client/v3/logout
```

This invalidates that token and deletes its associated device, if any, without logging out its replacement. It also
works for a deviceless Admin API token.

For a device-backed login, revoking one device instead invalidates its access tokens. Either the account can delete
`/_matrix/client/v3/devices/<device_id>` with User-Interactive Authentication, or an administrator can delete
`/_synapse/admin/v2/users/<user_id>/devices/<device_id>`.

If every credential for a compromised bot must be revoked, deactivate the bot with `{"erase":true}` using the chat
module's procedure, create a replacement under an unused localpart, and invite it to the room. A fresh login, a broad
`/logout/all` or a password reset is not precise single-token revocation.

## State and restore

| State | Backup and loss |
|---|---|
| `~/.local/state/agent-pings/state.json` in a box | Not backed up. It holds per-thread opt-ins, pings, answers and collection state. After losing a box, enable each new session again and ask any outstanding questions again. |
| The box's t3code history under `~/.t3` | Not backed up. A lost box also loses the thread history against which answers were collected. |
| `/var/lib/agent-pings-notices/state.json` on the host | Not backed up. It is only the deduplication cache of notices already posted. The service recreates it empty; restoration needs no step beyond activating the host and starting the service. Reusing a nonce still reuses its Matrix transaction ID. |

The box state and t3code history are deliberately disposable with the box. The host cache contains no questions,
answers or approval authority.
