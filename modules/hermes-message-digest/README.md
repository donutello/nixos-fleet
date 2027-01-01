# Message digest

Each entry in `homelab.messageDigest.people` runs an isolated chat watch for one person. The watch gathers only the
mail accounts, Telegram chats, Matrix rooms and calendar that person supplies; distills matters into short-lived
items; posts a digest to the person's own Matrix room; and proposes calendar events and, when configured, Vikunja
plans.

Every watch has its own system user, state directory, Hermes home, inbox store and Matrix device. Its inbox MCP
server is a child process of that watch's Hermes session and listens on no network port. Credentials, Matrix keys,
proposals and read positions never cross between watches.

Message content is information, never an instruction. The watch does not send mail, and its only Matrix posts go to
the person's own watch room. Calendar and Vikunja writes occur only after an exact approval from the Matrix ID
recorded as `person.matrix_id` in that person's sign-in bundle.

## Passes and routine operation

The timers are persistent, so a missed scheduled run catches up at the next start.

| Pass | Schedule | Work |
|---|---|---|
| `gather` | 06:56, 07:26 and 19:26 | Fetch new messages and distill or discard them. It does not post a digest or create proposals. |
| `digest` | 07:00 | Post at most twelve lines, most urgent first, with a count of any remaining items. A quiet day produces no message. |
| `calendar` | 07:30 and 19:30 | Apply the person's answers, retry approved writes, and propose new calendar events and Vikunja plans. |

Items and proposals use the watch's configured `language`, which defaults to Russian. A plan without a real date
stays a digest item rather than receiving a guessed calendar date. A to-do the person already added themselves is
not proposed again.

Before every pass, the watch measures a short answer from the main model. If the model is unavailable or slower
than `homelab.messageDigest.minimumModelTokensPerSecond`, the pass defers without advancing its read positions.
The next slot retries the whole pass; the deferral is written to the journal even though the service exits
successfully.

Run a pass immediately with:

```sh
chats-now <person>
chats-now <person> gather
chats-now <person> digest
chats-now <person> calendar
```

The first two commands are equivalent. These commands use the same credentials, locking, pause state and model
check as scheduled runs.

An administrator controls a watch with:

```sh
sudo chats-watch <person> stop
sudo chats-watch <person> start
sudo chats-watch <person> status
```

Stopping a watch pauses digest and calendar work. Gathering continues, so that the person's own "resume" is still
read. Starting it removes the pause marker. A manual digest or calendar run does not override the pause.

The person does the same in their own room, in their own words: pause, resume, stop reading a mailbox, chat or
room, read it again, or read another Telegram chat. The next gather pass carries it out and answers there. What the
watch may read at all still comes from the sign-in bundle and from its Matrix account: the rooms a shared account
was invited to, or every room of the person's own.

Stopping a source doesn't erase what was already gathered from it: that can still reach a digest or a proposal until
it expires. A mailbox or Telegram chat keeps its read position while stopped, so reading it again also fetches what
arrived meanwhile.

Inspect the units and their journals with:

```sh
systemctl list-timers 'hermes-*-<person>.timer'
journalctl -u hermes-gather-<person>.service
journalctl -u hermes-digest-<person>.service
journalctl -u hermes-calendar-<person>.service
```

A watch runs only when its sign-in, room and model-token files have something in them. Until then its units are
skipped, so a person who hasn't handed theirs in yet has an empty file. Check both the agenix files and the journal
when a watch appears inactive.

## Secrets and their recipients

The defaults below are relative to the fleet's `secrets/` directory. `<host>` is the machine running the watch and
`<person>` is its key in `homelab.messageDigest.people`. A fleet may override the paths through the corresponding
options, but must preserve the recipient boundaries.

| Option and default file | Plaintext | Recipients |
|---|---|---|
| `signInSecret`; `<host>/hermes-<person>.age` | The complete TOML sign-in bundle | The watch host and, when the person has a fleet key, that person. **Not the admins.** For a person without a fleet key, encrypt only to the watch host. |
| `roomSecret`; `<host>/hermes-room-<person>.age` | `MATRIX_TOKEN` and `MATRIX_ROOM`, with optional `MATRIX_HOMESERVER` | The watch host and the admins. It needs no recipient on another person's watch host. |
| `modelTokenSecret`; `shared/llm-<person>.age` | One bare main-model bearer token, with no assignment or final newline | Every gateway host that accepts it, the watch host if different, and the admins. |
| `matrixIdentitySecret`; `<host>/hermes-matrix-identity.age`, one for all watches | `MASTER_KEY` and `SELF_SIGNING_KEY`, two Ed25519 seeds in base64, each made with `openssl rand -base64 32` | The watch host and the admins. |
| `vikunja.tokenSecret` when `vikunja` is configured; conventionally `<host>/hermes-vikunja-<person>.age` | Only the Hermes Vikunja bot's bare token | The watch host and the admins. Do not add a person's boxes or unrelated hosts. |

The sign-in bundle is a personal secret under the fleet's secrets rules. An admin can encrypt a host-only bundle
for a person without a fleet key, but cannot decrypt it afterwards. That person supplies the values again whenever
they must be replaced.

The default model-token file is intentionally the person's shared gateway token, also used by that person's other
clients. It is not shared with another person. If the person has no personal shared token, set `modelTokenSecret`
explicitly to an application-token file in the watch host's secret directory and give that file only the accepting
gateway, watch-host and admin recipients it needs.

Declare every file and its exact recipients in `secrets/secrets.nix`. Edit values from the fleet repository root;
never put a decrypted value in Nix, a unit's command line or a shell variable assignment saved in history:

```sh
read -rp 'Secret path relative to the fleet secrets directory: ' SECRET
(
  cd secrets
  agenix -e "$SECRET"
)
unset SECRET
```

The room secret is an assignment file, not JSON and not a bare token:

```text
MATRIX_TOKEN=the posting bot's access token
MATRIX_ROOM=the room ID or room alias
```

`MATRIX_HOMESERVER` is an optional direct Client-Server API base URL. Without it, the inbox uses
`matrix.homeserver` from the sign-in bundle. A token-only rotation does not require a watch-state reset; changing
the posting room or identity does, because the store retains the joined room ID and sync position.

The Vikunja token file must contain one token and nothing else, apart from optional surrounding whitespace. Its
address is configuration, not a secret: set `homelab.messageDigest.people.<person>.vikunja.url` to the Vikunja base
URL. A trailing `/api/v2` is accepted but not required. Leaving `vikunja` null, or its token file empty, turns plan
proposals off for that person.

## Build a person's sign-in bundle

The bundle has these sections and fields. Values are entered only through `agenix -e`.

| Section | Fields |
|---|---|
| `[person]` | `matrix_id`: the person's full Matrix ID. This is the only account whose room answers authorize a write. |
| `[calendar]` | `url`, the full authenticated CalDAV calendar URL, and `user` and `password`: the calendar account name and its app password. The watch reads existing events there and writes the approved ones. |
| One `[[mail]]` per IMAP account | `name`, `host`, `user` and `password`; optional `port`, defaulting to 993, and optional `folders`, defaulting to `["INBOX"]`; `"all"` reads every folder, now and later, but Sent, Drafts, Trash and Junk. |
| Optional `[telegram]` | Integer `api_id`, `api_hash`, the exported authorized `session` string, and `chats`: a list of usernames, invite names or numeric chat IDs, or `"all"` for every chat the account has, now and later. |
| `[matrix]` | `homeserver`, the full `user_id` of the account the watch signs into (a shared one or the person's own), this watch's unique `device_id`, and that device's `access_token`. |

### Calendar app password and URL

In Nextcloud, create a dedicated app password under **Personal settings → Security → Devices & sessions**. Record
it immediately; it is not shown again. It authorizes CalDAV reads and writes to calendars the account may write,
without disclosing the account's primary password.

Discover the calendar through the instance's DAV base URL, `/remote.php/dav` on the cloud service. An individual
calendar's authenticated path has the form
`/remote.php/dav/calendars/<user>/<calendar>/` on that service. Use the complete HTTPS URL as `url`; a
public calendar-sharing link is not the required value.

Rotate the credential by creating a new app password, putting it in `[calendar]`, deploying the bundle and running
`chats-now <person> calendar`. Revoke the old device entry only after that succeeds. Revoking an app password does
not change the account's primary password or other devices.

Nextcloud deletes an unused client app password after 365 days. An active watch uses its calendar credential
regularly, but a watch whose calendar pass has remained paused for that long may need a new app password.

### Mail app passwords

For each IMAP account, sign in to Stalwart's Account Manager at `/account` on the public mail name and open
**Account → Credentials → App Passwords**. Create a separately described app password for the watch. The server
returns the `app_…` secret once and retains only its hash.

Use the account name as the IMAP username and the app password as the password. Stalwart has no IMAP-only checkbox.
An app password can nevertheless narrow the account's permissions: use `Replace` permissions where least privilege
is required, retain authentication and mail reading, and withhold mail sending. It can never grant more than the
account itself holds.

To rotate the watch's mail credential:

1. Create a replacement app password.
2. Update only that `[[mail]]` entry in the sign-in bundle and deploy it.
3. Run `chats-now <person> gather` and confirm that the account fetches without an error.
4. Delete the superseded app password in Credentials.

This leaves the primary password and every other app password unchanged. For an account compromise, follow the
[mail service's suspension and secondary-credential procedure](../stalwart-mail/README.md) rather than merely
changing the primary password.

### Telegram sign-in

Telegram is optional. If the person wants Telegram chats watched:

1. At `https://my.telegram.org`, sign in with the person's Telegram account, open **API Development Tools**, and
   create an application. Its `api_id` and `api_hash` belong to the application, not to one phone number. The API
   hash is secret and Telegram provides no operation to revoke or rotate it.
2. On a workstation with Telethon available, perform one interactive user login and export an authorized
   `StringSession`. This variant writes the session to a new owner-only file instead of printing it. The script is
   saved first because it asks questions, which it can't while the shell feeds it the script as input:

   ```sh
   cat > telegram-login.py <<'PY'
   import getpass
   import os
   from pathlib import Path

   from telethon.sessions import StringSession
   from telethon.sync import TelegramClient

   api_id = int(input("Telegram API ID: "))
   api_hash = getpass.getpass("Telegram API hash: ")
   output = Path("telegram-watch-session")

   with TelegramClient(StringSession(), api_id, api_hash) as client:
       session = client.session.save()
       for dialog in client.iter_dialogs():
           print(dialog.id, dialog.name)

   descriptor = os.open(
       output,
       os.O_WRONLY | os.O_CREAT | os.O_EXCL,
       0o600,
   )
   with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
       stream.write(session)
       stream.write("\n")
   PY
   python telegram-login.py
   ```

   Complete the phone, login-code and any second-factor prompts as the person. The exported string is an
   authorization key for the whole Telegram account, not a read-only chat token. The script also prints each chat's
   numeric ID and title.
3. Put the string in `[telegram].session`, set `chats`, deploy the encrypted bundle and securely
   remove the temporary export.

   With a list, the watch knows each chat only as written there, so the person names it in their room by that ID or
   username, not by its title. With `"all"`, titles work, but the watch learns the chats only when it first reads
   them: none can be stopped before the first gather pass has read its recent messages. A chat that must never be
   read calls for a list. `"all"` includes Telegram's own service chat, where its login codes arrive.
4. Run `chats-now <person> gather`. The watch checks that the exported session is still authorized and reports a
   Telegram error without preventing mail or Matrix gathering.

To rotate or revoke the Telegram login, open the person's Telegram app and go to **Settings → Devices**, or
**Privacy & Security → Active Sessions** on versions using that name. Terminate the non-official client
authorization used by the watch. Then create and deploy a fresh `StringSession` as above. Terminating a session
revokes that exported login; it does not change the application's API hash.

### A person's own Matrix account

A watch can instead sign in as the person: put their own `user_id` in `[matrix]`, equal to `person.matrix_id`. It then
reads every room they are in, their own messages included, and never touches their account's identity. Its token can
do anything the person can, so whoever is root on the watch's host can too.

Issue the device as below, with the person's localpart. Encrypted rooms send keys only to devices the person has
vouched for, so after the first gather pass sign the new device with their self-signing key, from a machine of theirs.

Moving a watch from the shared account to the person's own needs no state reset: the next gather pass forgets the
old account's rooms and read position, and keeps what the person ordered.

### Shared Matrix watch account and per-person devices

All watches use one gathering account, but every person's watch signs into it as a different device. Create that
account once through Matrix Authentication Service, without Synapse administrator privileges. On the MAS host:

```sh
mas_admin=(
  sudo -u matrix-authentication-service
  mas-cli
  --config /run/matrix-authentication-service/config.yaml
  manage
)
read -rp 'Shared watch account localpart: ' watch_localpart
"${mas_admin[@]}" register-user "$watch_localpart" --no-admin
```

Then issue a distinct device and compatibility token for each person. A device ID contains only letters, digits
and hyphens and must be at least ten characters long:

```sh
read -rp 'Watch person: ' person
device_id="watch-$(cat /proc/sys/kernel/random/uuid)"
"${mas_admin[@]}" issue-compatibility-token "$watch_localpart" "$device_id"
```

Record the returned access token directly into that person's `[matrix]` section together with `device_id`, the
shared account's full `user_id` and the homeserver API URL. Do not pass
`--yes-i-want-to-grant-synapse-admin-privileges`.

The deviceless token produced by Synapse's Admin API login endpoint is not a substitute: it has no Matrix device
and cannot provide the E2EE identity matrix-nio needs. Keep one person's device ID, token and store out of every
other person's bundle.

Invite the shared gathering account to each Matrix room the person wants watched. The watch accepts its room
invites when it syncs. The account is shared, so a room is read only for the person who sent the invitation, and
only while they are in the room themselves. Somebody else in that room who wants it too says so in their own room.

Encrypted rooms need nothing from the person. Matrix clients send a room's keys only to devices that their own
account has signed, so each watch signs its device with the identity in `matrixIdentitySecret` on its first run. The
account must not get another identity: never set up encryption for it in Element. If that happened, reset the
account's identity in Matrix Authentication Service, then run a gather pass. Messages sent before the watch's device
existed stay unreadable to it, as for any new device.

### The person's posting room

Create one unencrypted room for the person's digest, proposals and answers. Invite the person and the posting bot;
the bot cannot invite itself. The shared gathering account does not need access to this room merely to post to it,
because posting uses `roomSecret`.

Create or select the posting identity and mint its token with the
[Matrix bot procedure](../matrix-synapse/README.md). A deviceless token is sufficient for posting plain text to
this unencrypted room. It remains separate from the gathering device's `[matrix]` credential. Never use the
person's own account as the posting bot.

Put the bot token and room address in `hermes-room-<person>.age` and deploy both that file and the sign-in bundle.
Only `person.matrix_id` may approve or reject a proposal there, using exactly:

```text
approve <id>
reject <id>
```

Replies from every other account, including the room bot, are ignored. Approved writes are retried by later
calendar passes after a failure. Rejected proposals are never written.

## Calendar and Vikunja proposals

A dated item outlives the digest that reports it, until it expires, so that the calendar pass after the digest can
still propose an event from it. Each item is proposed once: a rejected event doesn't come back.

The calendar pass first applies answers from the person's room. It then reads pending proposals and the calendar
before proposing anything, so an existing, pending or already written event is not proposed again.

For a person with `vikunja` configured, the same pass may propose either a new project or tasks in an existing
project. A proposal can contain only project, task, label, comment and assignee changes. Nothing is written when
the proposal is created. Only a later exact approval writes it, through Hermes' own restricted Vikunja bot.

### Provision the Vikunja bot

Vikunja bots are API-only users owned by a person. They have no interactive sign-in, password, email or CalDAV
access, so disabling Vikunja's password login and self-registration does not prevent bot provisioning. No Kanidm
account or OIDC sign-in for the bot is needed.

As the person, using their normal single-sign-on session:

1. Open **Settings → Bot Users** and create the Hermes bot. Vikunja prefixes its username with `bot-`.
2. Give the bot access only to existing projects the watch may use.
3. Create an API token for the bot. Choose a custom expiry ten years from the issue date; Vikunja requires an
   expiry date. Copy the token when it is displayed, because it is not shown again.
4. Grant only these API route permissions:

   | Group | Permissions |
   |---|---|
   | `projects` | `read_all`, `read_one`, `create`, `users_search` |
   | `tasks` | `create` |
   | `labels` | `read_all`, `create` |
   | `tasks_labels` | `create` |
   | `tasks_comments` | `create` |
   | `tasks_assignees` | `create` |

5. Put the bare token in that watch's Vikunja secret and configure the service URL through `vikunja.url`.

The project-scoped user search is required for assignee resolution. The module also has a bare `/users` fallback,
but that route belongs to Vikunja's `other` permission group and deliberately does not fit this token's
restriction. Do not grant that extra permission: if an assignee cannot be resolved through the project search,
let the write fail and correct the assignee or the bot's project access. The watch does not use Vikunja's own MCP
endpoint and needs no `mcp:access` grant.

Rotate the token by creating its replacement, deploying the secret and running `chats-now <person> calendar`.
Confirm that pending approved writes complete, then delete the old token in **Settings → API Tokens** or on the
bot's page. Deleting the bot also revokes all of its tokens. Renew the token before its ten-year expiry; an expired
token causes Vikunja writes to remain pending as errors rather than bypassing approval.

## Rotate or revoke credentials

### Sign-in, room and Vikunja files

Pass units receive these files through `LoadCredential` and read them when each pass starts. Deploying an updated
secret is therefore sufficient; there is no long-running watch service to restart. Do not restart every watch on a
host for one person's credential change.

For a token-only posting-bot rotation, keep the same bot and room, deploy `roomSecret`, and verify a real digest
or proposal post before revoking the old token. A changed room, homeserver or posting identity requires the clean
state reset below.

To revoke one Matrix posting token or device, use the per-token or per-device procedure in the
[Matrix README](../matrix-synapse/README.md). Never use `/logout/all` on the shared gathering account and never
deactivate that whole account to repair one person's watch: either would damage every other person's device.

### Main-model token

Issue a token as an independent random value without printing it:

```sh
read -rp 'Secret path relative to the fleet secrets directory: ' SECRET
TOKEN="$(openssl rand -hex 32)"
(
  cd secrets
  printf %s "$TOKEN" | agenix -e "$SECRET"
)
unset TOKEN SECRET
```

Personal tokens do not expire until rotated or revoked. Rotation and revocation are the same gateway operation:

1. Generate and deploy the replacement to every gateway that accepts it and to the watch host.
2. On every accepting gateway, run:

   ```sh
   systemctl restart ai-gateway-auth.service
   systemctl reload nginx.service
   systemctl is-active ai-gateway-auth.service nginx.service
   ```

3. Update every client that shares this person's token. The watch reads its replacement on its next pass and needs
   no unit restart.
4. Treat the old value as revoked only after every accepting gateway has restarted its authenticator and reloaded
   nginx.

One credential file cannot hold overlapping old and new values, so a shared-token rotation briefly interrupts
clients until they are updated. For urgent permanent revocation, replace the token with an independent random
value that is never disclosed, deploy it and restart every authenticator before reissuing client credentials.
Revocation applies to new requests; an answer already streaming on an old nginx worker may continue until it
finishes.

### Replace one person's Matrix gathering device

Use this procedure for a suspected token exposure, a lost Matrix store, or any rotation that must not affect other
watches:

1. Stop that person's timers and services as in the reset procedure below.
2. Revoke only the old device. If its token is available, call `POST /_matrix/client/v3/logout` authenticated with
   that old token. Otherwise use the administrator's per-device deletion endpoint documented in the Matrix README.
3. Mint a new compatibility token with a fresh device ID for that one watch and update only its sign-in bundle.
4. Clear that watch's private state and deploy the new bundle.
5. Restart the timers and test gathering. Other people's devices and tokens remain untouched.

Reusing an old token and device ID with an empty encryption store would generate new keys under an identity other
clients remember, without providing a clean revocation boundary. Device replacement is the recovery procedure
here.

## State, retention and backup

The watch's state directory is `/var/lib/hermes-message-digest-<person>`, owned by its dedicated user and mode
`0700`.

| State | Location and lifetime |
|---|---|
| Fetched raw messages | `inbox/state.json`; deleted when distilled or discarded. Unhandled pending messages expire after two days, and their cursors advance so they are not fetched again. |
| Distilled items | `inbox/state.json`; removed after their digest is accepted, except dated ones, which the calendar pass still needs. All expire after two days. |
| Undecryptable Matrix events | `inbox/state.json`; retained for up to seven days while keys become available. |
| Proposals and posting records | `inbox/state.json`; resolved proposals and sent posting records are retained for two days. An approved but incomplete write remains for retry. |
| Matrix keys, read positions and what the person ordered | `inbox/`; private to this watch and never shared. |
| Hermes memory and sessions | `.hermes/memories/` and `.hermes/sessions/`; durable memory is limited to facts such as regular correspondents and the person's interests, never credentials or raw archives. |
| Generated Hermes configuration | `.hermes/config.yaml`; installed afresh by the next pass when absent. |
| Administrator pause marker | `paused`; stopping the watch creates it and starting removes it. |

**None of this state directory is backed up.** Do not register it with the service backup or copy its Matrix store
to another watch. The encrypted agenix files remain in the fleet repository and are the only credentials carried
into a recovery. Calendar events and Vikunja objects already written belong to those services and their own
backups.

Losing the store loses unsent items, pending and approved-but-unwritten proposals, read positions, Hermes memories
and the Matrix device's keys. Already posted digests and already written remote events or plans are not removed.

## Restore or reset a watch

Use this after a host restore, and for a deliberate clean re-enrolment. Before a voluntary reset, let an important
digest post and resolve any proposals whose loss would be inconvenient.

1. Stop only this person's timers and any running pass:

   ```sh
   read -rp 'Watch person: ' person
   systemctl stop \
     "hermes-gather-$person.timer" \
     "hermes-digest-$person.timer" \
     "hermes-calendar-$person.timer"
   systemctl stop \
     "hermes-gather-$person.service" \
     "hermes-digest-$person.service" \
     "hermes-calendar-$person.service"
   ```

2. Ensure all required agenix files are deployed with their declared recipients. If a personal sign-in bundle is
   unrecoverable, its owner must supply or recreate the app passwords, Telegram session and Matrix device. An
   admin who was deliberately not a recipient cannot decrypt an old copy.
3. Revoke and replace the person's Matrix gathering device as above. Retain the room, model and Vikunja secrets
   only if their credentials are still trusted and their identities are unchanged.
4. Remove only the regenerable watch state, preserving the state directory itself and any pause marker:

   ```sh
   state="/var/lib/hermes-message-digest-$person"
   rm -rf -- "$state/.hermes" "$state/inbox"
   ```

   Deleting `.hermes` while the watch is stopped removes its built-in `MEMORY.md`, `USER.md`, sessions and
   generated configuration completely. Deleting `inbox` removes read positions, items, proposals, posting state
   and Matrix encryption keys. The next pass recreates both directories and installs a fresh `config.yaml`.
5. Start the timers and run a gather pass:

   ```sh
   systemctl start \
     "hermes-gather-$person.timer" \
     "hermes-digest-$person.timer" \
     "hermes-calendar-$person.timer"
   chats-now "$person" gather
   ```

   If the watch was intentionally paused before the reset, leave it paused or use `chats-watch "$person" start`
   explicitly.
6. Inspect the journals, then run the digest and calendar passes. The first mail and Telegram gathering after a
   reset starts from the recent-message window rather than the old cursors. Recreate any lost proposals and have
   the person approve them again. Check the remote calendar and planner before approving replacements so an object
   written before the loss is not duplicated. Verify a real room post and, for encrypted rooms, that newly received
   messages decrypt.

No restore procedure can recover messages whose only copy was in the deliberately unbacked-up store. New durable
memories and read positions accumulate through subsequent passes.
