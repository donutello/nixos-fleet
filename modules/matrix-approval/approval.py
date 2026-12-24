#!/usr/bin/env python3
import argparse
import asyncio
import grp
import html
import json
import os
from pathlib import Path
import pwd
import re
import shlex
import signal
import socket
import struct
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

# The bot puts these under each proposal, so that one click decides it.
REACTIONS = {"\u2705": "approve", "\u274c": "reject"}
FINAL_STATES = {"failed", "rejected", "succeeded"}
HTTP_TIMEOUT = 15.0
OUTPUT_LIMIT = 64 * 1024
POLL_SECONDS = 1.0
REQUEST_LIMIT = 64 * 1024
MAX_PROPOSAL_BYTES = 60_000
RETRY_SECONDS = 5.0


def peer_uid(connection):
    credentials = connection.getsockopt(
        socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")
    )
    _pid, uid, _gid = struct.unpack("3i", credentials)
    return uid


class ApprovalError(Exception):
    pass


class MatrixError(Exception):
    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


class Store:
    def __init__(self, path):
        self.path = Path(path)
        if self.path.exists():
            try:
                data = json.loads(self.path.read_text(encoding="utf-8"))
            except (OSError, ValueError) as error:
                raise ApprovalError(f"cannot load approval state: {error}") from error
        else:
            data = {"channels": {}, "requests": {}, "version": 1}
        if (
            not isinstance(data, dict)
            or data.get("version") != 1
            or not isinstance(data.get("channels"), dict)
            or not isinstance(data.get("requests"), dict)
        ):
            raise ApprovalError("approval state has an unsupported format")
        self.data = data

    def save(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        descriptor, temporary = tempfile.mkstemp(
            dir=self.path.parent, prefix=".approval-state-"
        )
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
                json.dump(self.data, stream, ensure_ascii=False, sort_keys=True)
                stream.write("\n")
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, self.path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class MatrixClient:
    def __init__(self, homeserver, token):
        self.base = homeserver.rstrip("/") + "/_matrix/client/v3"
        self.token = token
        self.opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}), NoRedirect()
        )

    def _request_sync(self, method, path, body=None, query=None):
        url = self.base + path
        if query is not None:
            url += "?" + urllib.parse.urlencode(query)
        data = None
        headers = {
            "Accept": "application/json",
            "Authorization": f"Bearer {self.token}",
        }
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(
            url, data=data, headers=headers, method=method
        )
        try:
            with self.opener.open(request, timeout=HTTP_TIMEOUT) as response:
                payload = response.read()
        except urllib.error.HTTPError as error:
            detail = error.read(2048).decode("utf-8", errors="replace")
            code = None
            try:
                problem = json.loads(detail)
                detail = problem.get("error", detail)
                code = problem.get("errcode")
            except ValueError:
                pass
            raise MatrixError(
                f"Matrix returned HTTP {error.code}: {detail}", code
            ) from error
        except (OSError, urllib.error.URLError) as error:
            raise MatrixError(f"Matrix request failed: {error}") from error
        try:
            result = json.loads(payload) if payload else {}
        except ValueError as error:
            raise MatrixError("Matrix returned invalid JSON") from error
        if not isinstance(result, dict):
            raise MatrixError("Matrix returned an unexpected response")
        return result

    async def request(self, method, path, body=None, query=None):
        return await asyncio.to_thread(self._request_sync, method, path, body, query)

    async def whoami(self):
        return await self.request("GET", "/account/whoami")

    async def join(self, room):
        quoted = urllib.parse.quote(room, safe="")
        return await self.request("POST", f"/join/{quoted}", {})

    async def send(self, room_id, transaction, content, kind="m.room.message"):
        room = urllib.parse.quote(room_id, safe="")
        txn = urllib.parse.quote(transaction, safe="")
        return await self.request("PUT", f"/rooms/{room}/send/{kind}/{txn}", content)

    async def sync(self, since, senders):
        sync_filter = {
            "account_data": {"types": []},
            "presence": {"types": []},
            "room": {
                "account_data": {"types": []},
                "ephemeral": {"types": []},
                "include_leave": False,
                "state": {"types": ["m.room.encryption"]},
                "timeline": {
                    "senders": sorted(senders),
                    "types": ["m.reaction"],
                },
            },
        }
        query = {
            "filter": json.dumps(sync_filter, separators=(",", ":")),
            "timeout": 0,
        }
        if since is not None:
            query["since"] = since
        return await self.request("GET", "/sync", query=query)


def secret_values(path):
    values = {}
    for raw_line in Path(path).read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        key, separator, value = line.partition("=")
        if not separator or not key:
            raise MatrixError(f"{path} is not an assignment file")
        values[key] = value
    return values


def reaction_decision(event):
    """The event a person's reaction is on, and what it decides; None for anything else."""
    content = event.get("content")
    relation = content.get("m.relates_to") if isinstance(content, dict) else None
    if event.get("type") != "m.reaction" or not isinstance(relation, dict):
        return None
    key = relation.get("key")
    proposal = relation.get("event_id")
    if (
        relation.get("rel_type") != "m.annotation"
        or not isinstance(key, str)
        or not isinstance(proposal, str)
    ):
        return None
    # Some clients add the mark that asks for the coloured picture.
    decision = REACTIONS.get(key.rstrip("\ufe0f"))
    return None if decision is None else (proposal, decision)


def shown_as_is(text):
    """HTML that shows exactly this text. Element decodes entities twice, so without the split a line holding
    "&#x202e;" would be shown reversed, and one holding "&amp;" as if it held "&"."""
    return html.escape(text).replace("&amp;", "<span>&amp;</span>")


def proposal_message(record):
    """What the approver sees: the action, its arguments as code, and who asks."""
    arguments = record["arguments"]
    # A lone argument is shown as it is: quoting would only make a shell line harder to read.
    code = arguments[0] if len(arguments) == 1 else shlex.join(arguments)
    requester = record["requester"]
    if record["box"] is not None:
        requester += f" (box {record['box']})"
    source = f"{record['host']}/{record['verb']}, asked by {requester}, request {record['request']}"
    lines = [record["description"], code, source]
    title, block, small = (shown_as_is(line) for line in lines)
    return {
        "body": "\n".join(line for line in lines if line),
        "format": "org.matrix.custom.html",
        # Not a <pre> block: Element cuts its long lines off, and a hidden end could be approved unseen.
        "formatted_body": f"<p><strong>{title}</strong></p>"
        + (f"<p><code>{block}</code></p>" if block else "")
        + f"<p><sub>{small}</sub></p>",
        "msgtype": "m.text",
    }


def output_text(data):
    omitted = len(data) > OUTPUT_LIMIT
    text = data[-OUTPUT_LIMIT:].decode("utf-8", errors="replace")
    return ("Earlier output was omitted.\n" if omitted else "") + text


def public_record(record):
    result = {}
    for key in (
        "arguments",
        "box",
        "decision",
        "decision_by",
        "description",
        "error",
        "host",
        "request",
        "requester",
        "returncode",
        "status",
        "stderr",
        "stdout",
        "verb",
    ):
        if key in record and record[key] is not None:
            result[key] = record[key]
    return result


class MatrixChannel:
    def __init__(self, service, name, configuration):
        self.service = service
        self.name = name
        self.configuration = configuration
        self.client = None
        self.room_id = None
        self.since = None
        self.state = None

    def log(self, error):
        print(
            f"approval channel {self.name}: {error}", file=sys.stderr, flush=True
        )

    @staticmethod
    def ensure_unencrypted(joined):
        for section in ("state", "timeline"):
            events = joined.get(section, {}).get("events", [])
            if any(
                event.get("type") == "m.room.encryption" for event in events
            ):
                raise MatrixError(
                    "an approval room must be unencrypted: the bot cannot encrypt"
                )

    def set_cursor(self, cursor, persist):
        self.since = cursor
        self.state["since"] = cursor
        if persist:
            self.service.store.save()

    async def setup(self):
        secret = secret_values(self.configuration["secretPath"])
        token = secret.get("DEVBOX_NOTIFY_TOKEN") or secret.get("MATRIX_TOKEN")
        room = secret.get("DEVBOX_NOTIFY_ROOM") or secret.get("MATRIX_ROOM")
        if not token or not room:
            raise MatrixError("the channel secret lacks its token or room")
        homeserver = secret.get(
            "DEVBOX_NOTIFY_HOMESERVER", self.configuration["homeserver"]
        )
        self.client = MatrixClient(homeserver, token)

        identity = await self.client.whoami()
        bot = identity.get("user_id")
        if not bot:
            raise MatrixError("whoami returned no bot user ID")
        if bot == self.configuration["approver"]:
            raise MatrixError("the approval bot and approver are the same account")
        joined = await self.client.join(room)
        self.room_id = joined.get("room_id")
        if not self.room_id:
            raise MatrixError("joining the approval room returned no room ID")

        channels = self.service.store.data["channels"]
        state = channels.setdefault(self.name, {})
        current_identity = {
            "bot": bot,
            "device": identity.get("device_id"),
            "room": self.room_id,
        }
        if any(state.get(key) != value for key, value in current_identity.items()):
            state.clear()
            state.update(current_identity)
            state["since"] = None
            self.service.store.save()
        self.state = state
        self.since = state.get("since")

        # Old room messages must never decide a request created later.
        if self.since is None:
            response = await self.client.sync(
                None, self.service.approvers(self.name)
            )
            joined_room = (
                response.get("rooms", {})
                .get("join", {})
                .get(self.room_id, {})
            )
            self.ensure_unencrypted(joined_room)
            cursor = response.get("next_batch")
            if not isinstance(cursor, str):
                raise MatrixError("sync returned no next_batch token")
            self.set_cursor(cursor, persist=True)

    def pending(self):
        records = [
            record
            for record in self.service.store.data["requests"].values()
            if record["channel"] == self.name and record["status"] == "pending"
        ]
        return sorted(records, key=lambda record: (record["created"], record["request"]))

    async def publish(self):
        for record in self.pending():
            if record["proposal_event"] is not None:
                continue
            # The stored transaction makes a send with a lost response safe to retry.
            response = await self.client.send(
                self.room_id, record["transaction"], proposal_message(record)
            )
            event_id = response.get("event_id")
            if not isinstance(event_id, str):
                raise MatrixError("sending a proposal returned no event ID")
            record["proposal_event"] = event_id
            self.service.store.save()

    async def offer_reactions(self):
        for record in self.pending():
            if record["proposal_event"] is None or record.get("reactions_offered"):
                continue
            for key, decision in REACTIONS.items():
                relation = {
                    "event_id": record["proposal_event"],
                    "key": key,
                    "rel_type": "m.annotation",
                }
                try:
                    await self.client.send(
                        self.room_id,
                        f"{record['transaction']}-{decision}",
                        {"m.relates_to": relation},
                        kind="m.reaction",
                    )
                except MatrixError as error:
                    # Already there: the service stopped before it could note that it had sent it.
                    if error.code != "M_DUPLICATE_ANNOTATION":
                        raise
            record["reactions_offered"] = True
            self.service.store.save()

    async def receive(self):
        response = await self.client.sync(
            self.since, self.service.approvers(self.name)
        )
        cursor = response.get("next_batch")
        if not isinstance(cursor, str):
            raise MatrixError("sync returned no next_batch token")
        joined = (
            response.get("rooms", {}).get("join", {}).get(self.room_id, {})
        )
        self.ensure_unencrypted(joined)
        events = joined.get("timeline", {}).get("events", [])
        for event in events:
            self.service.consider(self.name, event)
        self.set_cursor(cursor, persist=bool(events))

    async def run(self):
        while True:
            try:
                await self.setup()
                break
            except Exception as error:
                self.log(error)
                await asyncio.sleep(RETRY_SECONDS)
        while True:
            try:
                await self.publish()
                await self.receive()
                # Last, so that a refused reaction holds up neither a proposal nor a decision.
                await self.offer_reactions()
            except Exception as error:
                self.log(error)
                await asyncio.sleep(RETRY_SECONDS)
            else:
                await asyncio.sleep(POLL_SECONDS)


class ApprovalService:
    def __init__(self, configuration):
        self.configuration = configuration
        self.commands = configuration["commands"]
        for command in self.commands.values():
            for argument in command["arguments"]:
                try:
                    re.compile(argument["pattern"])
                except re.error as error:
                    raise ApprovalError(
                        f"invalid argument pattern for {argument['name']}: {error}"
                    ) from error

        self.socket_group = grp.getgrnam(configuration["socketGroup"]).gr_gid
        self.requesters_by_uid = {}
        for username, requester in configuration["requesters"].items():
            try:
                uid = pwd.getpwnam(username).pw_uid
            except KeyError as error:
                raise ApprovalError(f"requester user does not exist: {username}") from error
            if uid in self.requesters_by_uid:
                raise ApprovalError("two requester names resolve to the same UID")
            self.requesters_by_uid[uid] = {
                **requester,
                "name": username,
                "uid": uid,
            }

        self.store = Store(configuration["state"])
        interrupted = False
        for record in self.store.data["requests"].values():
            # An interrupted process may already have acted; never run it twice.
            if record.get("status") == "running":
                record["status"] = "failed"
                record["error"] = (
                    "the service stopped while the command was running; "
                    "its outcome is unknown"
                )
                interrupted = True
        if interrupted:
            self.store.save()

        self.server = None
        self.channels = {}
        self.tasks = set()
        self.command_locks = {}

    def spawn(self, coroutine):
        task = asyncio.create_task(coroutine)
        self.tasks.add(task)

        def finished(completed):
            self.tasks.discard(completed)
            if not completed.cancelled():
                error = completed.exception()
                if error is not None:
                    print(f"approval task failed: {error}", file=sys.stderr, flush=True)

        task.add_done_callback(finished)
        return task

    async def start(self):
        socket_path = self.configuration["socket"]
        os.makedirs(os.path.dirname(socket_path), exist_ok=True)
        if os.path.lexists(socket_path):
            os.unlink(socket_path)
        self.server = await asyncio.start_unix_server(
            self.handle_client, path=socket_path, limit=REQUEST_LIMIT
        )
        os.chown(socket_path, 0, self.socket_group)
        os.chmod(socket_path, 0o660)

        for record in self.store.data["requests"].values():
            if record.get("status") == "approved":
                self.spawn(self.execute(record))
        for name, configuration in self.configuration["channels"].items():
            channel = MatrixChannel(self, name, configuration)
            self.channels[name] = channel
            self.spawn(channel.run())

    async def close(self):
        if self.server is not None:
            self.server.close()
            await self.server.wait_closed()
        for task in list(self.tasks):
            task.cancel()
        if self.tasks:
            await asyncio.gather(*list(self.tasks), return_exceptions=True)
        self.store.save()
        if os.path.lexists(self.configuration["socket"]):
            os.unlink(self.configuration["socket"])

    def approvers(self, channel):
        approvers = {self.configuration["channels"][channel]["approver"]}
        approvers.update(
            record["approver"]
            for record in self.store.data["requests"].values()
            if record["channel"] == channel and record["status"] == "pending"
        )
        return approvers

    def submit(self, uid, payload):
        identity = self.requesters_by_uid.get(uid)
        if identity is None:
            raise ApprovalError("this user has no approval requester identity")
        host = payload.get("host")
        verb = payload.get("verb")
        arguments = payload.get("arguments")
        if not isinstance(host, str) or not isinstance(verb, str):
            raise ApprovalError("host and verb must be strings")
        if not isinstance(arguments, list) or not all(
            isinstance(argument, str) for argument in arguments
        ):
            raise ApprovalError("arguments must be a list of strings")

        command_name = f"{host}/{verb}"
        command = self.commands.get(command_name)
        if command is None:
            raise ApprovalError("the named command is not registered")
        if identity["channel"] != command["channel"]:
            raise ApprovalError("this requester cannot use the command's channel")
        if len(arguments) != len(command["arguments"]):
            raise ApprovalError("the command received the wrong number of arguments")

        values = {}
        for descriptor, value in zip(command["arguments"], arguments):
            if any(ord(character) < 32 or ord(character) == 127 for character in value):
                raise ApprovalError("arguments cannot contain control characters")
            if re.fullmatch(descriptor["pattern"], value) is None:
                raise ApprovalError(f"invalid argument: {descriptor['name']}")
            values[descriptor["name"]] = value

        argv = []
        for token in command["argv"]:
            if len(token) >= 3 and token.startswith("{") and token.endswith("}"):
                name = token[1:-1]
                argv.append(values.get(name, token))
            else:
                argv.append(token)

        requests = self.store.data["requests"]
        request_id = uuid.uuid4().hex[:8]
        while request_id in requests:
            request_id = uuid.uuid4().hex[:8]
        channel = command["channel"]
        box = identity["box"]
        unattended = box is not None and command["unattended"].get(box, False)
        record = {
            "approver": self.configuration["channels"][channel]["approver"],
            "arguments": arguments,
            "argv": argv,
            "box": box,
            "channel": channel,
            "command": command_name,
            "created": time.time(),
            "decision": "unattended" if unattended else None,
            "description": command["description"],
            "host": host,
            "proposal_event": None,
            "request": request_id,
            "requester": identity["name"],
            "status": "approved" if unattended else "pending",
            "transaction": uuid.uuid4().hex,
            "uid": uid,
            "verb": verb,
        }
        # Matrix refuses an event over 64 KiB, and the room's later requests would wait behind it for ever.
        if len(json.dumps(proposal_message(record))) > MAX_PROPOSAL_BYTES:
            raise ApprovalError("the request is too long to be shown for approval; shorten its arguments")
        requests[request_id] = record
        self.store.save()
        if unattended:
            self.spawn(self.execute(record))
        return public_record(record)

    def status(self, uid, request_id):
        record = self.store.data["requests"].get(request_id)
        if record is None or record["uid"] != uid:
            raise ApprovalError("request not found")
        return public_record(record)

    def dispatch(self, uid, payload):
        if not isinstance(payload, dict):
            raise ApprovalError("the request must be a JSON object")
        action = payload.get("action")
        if action == "submit":
            return self.submit(uid, payload)
        if action == "status":
            request_id = payload.get("request")
            if not isinstance(request_id, str):
                raise ApprovalError("request ID must be a string")
            return self.status(uid, request_id)
        raise ApprovalError("unknown socket action")

    async def handle_client(self, reader, writer):
        try:
            uid = peer_uid(writer.get_extra_info("socket"))
            data = await reader.read(REQUEST_LIMIT + 1)
            if len(data) > REQUEST_LIMIT:
                raise ApprovalError("request is too large")
            payload = json.loads(data)
            response = self.dispatch(uid, payload)
        except (ApprovalError, UnicodeError, ValueError) as error:
            response = {"error": str(error), "status": "refused"}
        except Exception as error:
            print(f"approval request failed: {error}", file=sys.stderr, flush=True)
            response = {"error": "internal request failure", "status": "refused"}
        try:
            writer.write(
                json.dumps(response, ensure_ascii=False, sort_keys=True).encode("utf-8")
                + b"\n"
            )
            await writer.drain()
        except (ConnectionError, OSError):
            pass
        finally:
            writer.close()
            try:
                await writer.wait_closed()
            except (ConnectionError, OSError):
                pass

    async def execute(self, record):
        lock = self.command_locks.setdefault(record["command"], asyncio.Lock())
        async with lock:
            if record["status"] != "approved":
                return
            record["status"] = "running"
            self.store.save()
            try:
                process = await asyncio.create_subprocess_exec(
                    *record["argv"],
                    cwd="/",
                    stdin=asyncio.subprocess.DEVNULL,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.PIPE,
                )
                stdout, stderr = await process.communicate()
            except Exception as error:
                record["status"] = "failed"
                record["error"] = f"could not run the command: {error}"
            else:
                record["returncode"] = process.returncode
                record["stdout"] = output_text(stdout)
                record["stderr"] = output_text(stderr)
                if process.returncode == 0:
                    record["status"] = "succeeded"
                else:
                    record["status"] = "failed"
                    record["error"] = (
                        f"command exited with status {process.returncode}"
                    )
            self.store.save()
            print(
                f"approval {record['request']}: {record['status']}",
                file=sys.stderr,
                flush=True,
            )

    def consider(self, channel_name, event):
        answer = reaction_decision(event)
        if answer is None:
            return
        proposal_event, decision = answer
        record = next(
            (
                candidate
                for candidate in self.store.data["requests"].values()
                if candidate["channel"] == channel_name
                and candidate["proposal_event"] == proposal_event
                and candidate["status"] == "pending"
            ),
            None,
        )
        if record is None or event.get("sender") != record["approver"]:
            return
        event_id = event.get("event_id")
        if not isinstance(event_id, str):
            return

        record["decision"] = decision
        record["decision_by"] = event["sender"]
        record["decision_event"] = event_id
        if decision == "reject":
            record["status"] = "rejected"
            record["error"] = "rejected in Matrix"
            self.store.save()
            return
        record["status"] = "approved"
        self.store.save()
        self.spawn(self.execute(record))


async def run_service(configuration):
    service = ApprovalService(configuration)
    await service.start()
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, stop.set)
    try:
        await stop.wait()
    finally:
        for sig in (signal.SIGINT, signal.SIGTERM):
            loop.remove_signal_handler(sig)
        await service.close()


def socket_call(socket_path, payload):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.connect(socket_path)
        connection.sendall(json.dumps(payload).encode("utf-8"))
        connection.shutdown(socket.SHUT_WR)
        chunks = []
        while True:
            chunk = connection.recv(65536)
            if not chunk:
                break
            chunks.append(chunk)
    response = json.loads(b"".join(chunks))
    if not isinstance(response, dict):
        raise ApprovalError("the service returned an invalid response")
    return response


def print_record(record):
    print(json.dumps(record, ensure_ascii=False, sort_keys=True), flush=True)


def follow(socket_path, request_id, record=None):
    last_status = None
    while True:
        if record is None:
            try:
                record = socket_call(
                    socket_path, {"action": "status", "request": request_id}
                )
            except (ApprovalError, OSError, ValueError) as error:
                print_record(
                    {
                        "error": str(error),
                        "request": request_id,
                        "status": "unavailable",
                    }
                )
                return 1
        status = record.get("status")
        if status == "refused":
            print_record(record)
            return 1
        if status != last_status:
            print_record(record)
            last_status = status
        if status in FINAL_STATES:
            return 0 if status == "succeeded" else 1
        record = None
        time.sleep(POLL_SECONDS)


def client_main(args):
    if bool(args.wait) == bool(args.command):
        raise ApprovalError("give either a command or --wait REQUEST_ID")
    try:
        if args.wait:
            return follow(args.socket, args.wait)
        if len(args.command) < 2:
            raise ApprovalError("usage: approval-request HOST VERB [ARGUMENT ...]")
        host, verb, *arguments = args.command
        record = socket_call(
            args.socket,
            {
                "action": "submit",
                "arguments": arguments,
                "host": host,
                "verb": verb,
            },
        )
        if record.get("status") == "refused":
            print_record(record)
            return 1
        return follow(args.socket, record["request"], record)
    except (ApprovalError, OSError, ValueError) as error:
        print_record({"error": str(error), "status": "unavailable"})
        return 1


def main():
    parser = argparse.ArgumentParser()
    modes = parser.add_subparsers(dest="mode", required=True)
    serve = modes.add_parser("serve")
    serve.add_argument("config")
    client = modes.add_parser("client")
    client.add_argument("--socket", required=True)
    client.add_argument("--wait", metavar="REQUEST_ID")
    client.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()

    if args.mode == "serve":
        configuration = json.loads(Path(args.config).read_text(encoding="utf-8"))
        asyncio.run(run_service(configuration))
        return 0
    return client_main(args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
