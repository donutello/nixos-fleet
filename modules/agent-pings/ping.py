#!/usr/bin/env python3
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

HTTP_TIMEOUT = 15.0
POLL_SECONDS = 2.0
REQUEST_LIMIT = 64 * 1024
RESPONSE_LIMIT = 1024 * 1024
T3_TIMEOUT = 45
TEXT_LIMIT = 12 * 1024


class PingError(Exception):
    pass


class MatrixError(Exception):
    pass


class Store:
    def __init__(self, path, empty):
        self.path = Path(path)
        self.empty = empty

    def _load(self):
        if not self.path.exists():
            return self.empty()
        try:
            data = json.loads(self.path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            raise PingError(f"cannot load {self.path}: {error}") from error
        if not isinstance(data, dict) or data.get("version") != 1:
            raise PingError(f"{self.path} has an unsupported format")
        return data

    def _save(self, data):
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        descriptor, temporary = tempfile.mkstemp(
            dir=self.path.parent, prefix=f".{self.path.name}-"
        )
        try:
            os.fchmod(descriptor, 0o600)
            with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
                json.dump(data, stream, ensure_ascii=False, sort_keys=True)
                stream.write("\n")
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, self.path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)

    def read(self):
        lock_path = self.path.with_suffix(self.path.suffix + ".lock")
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with lock_path.open("a+", encoding="utf-8") as lock:
            fcntl.flock(lock.fileno(), fcntl.LOCK_SH)
            return self._load()

    def update(self, operation):
        lock_path = self.path.with_suffix(self.path.suffix + ".lock")
        self.path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with lock_path.open("a+", encoding="utf-8") as lock:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
            data = self._load()
            result = operation(data)
            self._save(data)
            return result


def ping_state():
    return {"pings": {}, "threads": {}, "version": 1}


def notice_state():
    return {"sent": {}, "version": 1}


def public_record(record):
    result = {
        "id": record["id"],
        "ping": record["ping"],
        "question": record["question"],
        "status": record["status"],
        "thread": record["thread"],
    }
    if record.get("answer") is not None:
        result["answer"] = record["answer"]
    return result


def socket_call(path, payload, timeout=75):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(timeout)
        connection.connect(path)
        connection.sendall(json.dumps(payload).encode("utf-8"))
        connection.shutdown(socket.SHUT_WR)
        chunks = []
        size = 0
        while True:
            chunk = connection.recv(65536)
            if not chunk:
                break
            size += len(chunk)
            if size > RESPONSE_LIMIT:
                raise PingError("the service returned an oversized response")
            chunks.append(chunk)
    try:
        response = json.loads(b"".join(chunks))
    except (UnicodeError, ValueError) as error:
        raise PingError("the service returned an invalid response") from error
    if not isinstance(response, dict):
        raise PingError("the service returned an invalid response")
    if response.get("status") == "refused":
        raise PingError(response.get("error", "the service refused the request"))
    return response


def peer_uid(connection):
    credentials = connection.getsockopt(
        socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")
    )
    _pid, uid, _gid = struct.unpack("3i", credentials)
    return uid


def receive_request(connection):
    chunks = []
    size = 0
    while True:
        chunk = connection.recv(65536)
        if not chunk:
            break
        size += len(chunk)
        if size > REQUEST_LIMIT:
            raise PingError("request is too large")
        chunks.append(chunk)
    payload = json.loads(b"".join(chunks))
    if not isinstance(payload, dict):
        raise PingError("request must be a JSON object")
    return payload


class SocketListener:
    def __init__(self, path, uid, callback):
        self.path = path
        self.uid = uid
        self.callback = callback
        self.socket = None
        self.thread = None

    def start(self):
        if os.path.lexists(self.path):
            os.unlink(self.path)
        self.socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.socket.bind(self.path)
        os.chown(self.path, self.uid, -1)
        os.chmod(self.path, 0o600)
        self.socket.listen()
        self.socket.settimeout(1.0)
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _run(self):
        while self.socket is not None:
            try:
                connection, _ = self.socket.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(
                target=self._handle, args=(connection,), daemon=True
            ).start()

    def _handle(self, connection):
        with connection:
            try:
                payload = receive_request(connection)
                response = self.callback(peer_uid(connection), payload)
            except (PingError, UnicodeError, ValueError) as error:
                response = {"error": str(error), "status": "refused"}
            except Exception as error:
                print(f"agent-pings request failed: {error}", file=sys.stderr, flush=True)
                response = {"error": "internal request failure", "status": "refused"}
            try:
                connection.sendall(
                    json.dumps(response, ensure_ascii=False, sort_keys=True).encode("utf-8")
                )
            except (ConnectionError, OSError):
                pass

    def close(self):
        current = self.socket
        self.socket = None
        if current is not None:
            current.close()
        if self.thread is not None:
            self.thread.join(timeout=2)
        if os.path.lexists(self.path):
            os.unlink(self.path)


def run_listeners(listeners):
    stop = threading.Event()

    def request_stop(_signum, _frame):
        stop.set()

    previous = {}
    for sig in (signal.SIGINT, signal.SIGTERM):
        previous[sig] = signal.signal(sig, request_stop)
    try:
        for listener in listeners:
            listener.start()
        while not stop.wait(1):
            pass
    finally:
        for listener in listeners:
            listener.close()
        for sig, handler in previous.items():
            signal.signal(sig, handler)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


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


class MatrixChannel:
    def __init__(self, configuration):
        secret_path = configuration.get("secretPath")
        if not isinstance(secret_path, str):
            raise MatrixError("the notice secret is not declared")
        secret = secret_values(secret_path)
        token = secret.get("DEVBOX_NOTIFY_TOKEN") or secret.get("MATRIX_TOKEN")
        room = secret.get("DEVBOX_NOTIFY_ROOM") or secret.get("MATRIX_ROOM")
        if not token or not room:
            raise MatrixError("the channel secret lacks its token or room")
        homeserver = secret.get(
            "DEVBOX_NOTIFY_HOMESERVER", configuration["homeserver"]
        )
        self.base = homeserver.rstrip("/") + "/_matrix/client/v3"
        self.room = room
        self.token = token
        self.room_id = None
        self.opener = urllib.request.build_opener(
            urllib.request.ProxyHandler({}), NoRedirect()
        )

    def request(self, method, path, body=None):
        data = None
        headers = {
            "Accept": "application/json",
            "Authorization": f"Bearer {self.token}",
        }
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(
            self.base + path, data=data, headers=headers, method=method
        )
        try:
            with self.opener.open(request, timeout=HTTP_TIMEOUT) as response:
                payload = response.read()
        except urllib.error.HTTPError as error:
            detail = error.read(2048).decode("utf-8", errors="replace")
            try:
                problem = json.loads(detail)
                detail = problem.get("error", detail)
            except ValueError:
                pass
            raise MatrixError(f"Matrix returned HTTP {error.code}: {detail}") from error
        except (OSError, urllib.error.URLError) as error:
            raise MatrixError(f"Matrix request failed: {error}") from error
        try:
            result = json.loads(payload) if payload else {}
        except ValueError as error:
            raise MatrixError("Matrix returned invalid JSON") from error
        if not isinstance(result, dict):
            raise MatrixError("Matrix returned an unexpected response")
        return result

    def join(self):
        room = urllib.parse.quote(self.room, safe="")
        response = self.request("POST", f"/join/{room}", {})
        self.room_id = response.get("room_id")
        if not isinstance(self.room_id, str):
            raise MatrixError("joining the notices room returned no room ID")

    def send(self, transaction, text):
        if self.room_id is None:
            self.join()
        room = urllib.parse.quote(self.room_id, safe="")
        txn = urllib.parse.quote(transaction, safe="")
        response = self.request(
            "PUT",
            f"/rooms/{room}/send/m.room.message/{txn}",
            {"body": text, "msgtype": "m.text"},
        )
        event_id = response.get("event_id")
        if not isinstance(event_id, str):
            raise MatrixError("sending a notice returned no event ID")
        return event_id


class NoticeService:
    def __init__(self, configuration):
        self.configuration = configuration
        self.store = Store(configuration["state"], notice_state)
        self.channels = {}
        self.lock = threading.Lock()

    def post(self, person, payload):
        if payload.get("action") != "post":
            raise PingError("unknown notice action")
        nonce = payload.get("nonce")
        text = payload.get("text")
        if not isinstance(nonce, str) or re.fullmatch(r"[0-9a-f]{32}", nonce) is None:
            raise PingError("invalid notice nonce")
        if not isinstance(text, str) or not text.strip():
            raise PingError("notice text must be nonempty")
        if len(text.encode("utf-8")) > TEXT_LIMIT + 4096:
            raise PingError("notice text is too large")

        key = f"{person}/{nonce}"
        with self.lock:
            sent = self.store.read()["sent"].get(key)
            if sent is not None:
                return {"event": sent["event"], "status": "sent"}
            if person not in self.channels:
                channel = MatrixChannel(self.configuration["boxes"][person])
                channel.join()
                self.channels[person] = channel
            # The nonce is also the Matrix transaction, so retrying a lost response cannot post twice.
            event_id = self.channels[person].send(f"agent-ping-{nonce}", text)

            def record(data):
                data["sent"][key] = {"event": event_id, "time": time.time()}

            self.store.update(record)
            return {"event": event_id, "status": "sent"}

    def listener(self, person, configuration):
        def callback(uid, payload):
            if uid != configuration["uid"]:
                raise PingError("this user may not use the notice channel")
            return self.post(person, payload)

        path = Path(self.configuration["socketDirectory"]) / f"{person}.sock"
        return SocketListener(str(path), configuration["uid"], callback)


class PingService:
    def __init__(self, configuration):
        self.configuration = configuration
        self.store = Store(configuration["state"], ping_state)
        self.thread_locks = {}
        self.thread_locks_guard = threading.Lock()

    def thread_lock(self, thread):
        with self.thread_locks_guard:
            return self.thread_locks.setdefault(thread, threading.Lock())

    @staticmethod
    def validate_thread(thread):
        if not isinstance(thread, str) or not thread.strip():
            raise PingError("the session has no t3code thread identity")
        if any(ord(character) < 32 or ord(character) == 127 for character in thread):
            raise PingError("the thread identity contains control characters")
        return thread

    @staticmethod
    def validate_text(text):
        if not isinstance(text, str) or not text.strip():
            raise PingError("a ping needs a nonempty question or waiting notice")
        if len(text.encode("utf-8")) > TEXT_LIMIT:
            raise PingError("the ping text is too large")
        return text.strip()

    def create(self, thread, text):
        thread = self.validate_thread(thread)
        text = self.validate_text(text)
        with self.thread_lock(thread):
            def add(data):
                enabled = data["threads"].get(thread, {}).get("enabled", False)
                if not enabled:
                    raise PingError(
                        "pings are off for this session; its person must run "
                        f"agent-ping on {thread} from a t3code terminal"
                    )
                nonce = uuid.uuid4().hex
                identifier = nonce[:16]
                while identifier in data["pings"]:
                    nonce = uuid.uuid4().hex
                    identifier = nonce[:16]
                token = f"ping-{identifier}"
                record = {
                    "answer": None,
                    "collected": False,
                    "created": time.time(),
                    "event": None,
                    "id": identifier,
                    "nonce": nonce,
                    "ping": token,
                    "question": text,
                    "status": "unsent",
                    "thread": thread,
                }
                data["pings"][identifier] = record
                return record

            record = self.store.update(add)
            self.send(record["id"])
            return public_record(self.store.read()["pings"][record["id"]])

    def send(self, identifier):
        record = self.store.read()["pings"].get(identifier)
        if record is None:
            raise PingError("ping not found")
        if record["status"] != "unsent":
            return
        token = record["ping"]
        text = "\n".join(
            [
                f"Agent ping {token}",
                record["question"],
                "",
                "Answer in the same t3code thread with one line:",
                f"{token}: your answer",
                "A Matrix reply is not an answer.",
            ]
        )
        response = socket_call(
            self.configuration["noticeSocket"],
            {"action": "post", "nonce": record["nonce"], "text": text},
        )
        if response.get("status") != "sent":
            raise PingError("the notice service did not accept the ping")

        def mark(data):
            current = data["pings"][identifier]
            if current["status"] == "unsent":
                current["event"] = response.get("event")
                current["status"] = "waiting"

        self.store.update(mark)

    def show_thread(self, thread):
        environment = dict(os.environ)
        environment["HOME"] = self.configuration["home"]
        environment["NO_COLOR"] = "1"
        environment["T3CODE_HOME"] = self.configuration["t3Home"]
        try:
            result = subprocess.run(
                [self.configuration["t3"], "thread", "show", "--messages", "200", thread],
                capture_output=True,
                check=False,
                env=environment,
                text=True,
                timeout=T3_TIMEOUT,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            raise PingError(f"could not read the t3code thread: {error}") from error
        if result.returncode != 0:
            detail = result.stderr.strip() or result.stdout.strip()
            raise PingError(f"t3 thread show failed: {detail}")
        return re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", result.stdout)

    def refresh(self, thread):
        output = person_messages(self.show_thread(thread))

        def apply(data):
            for record in data["pings"].values():
                if record["thread"] != thread or record["status"] != "waiting":
                    continue
                # Only an explicit, uniquely addressed answer of the person resolves a ping: the agent knows the
                # token too and may write it in a message of its own.
                match = re.search(
                    rf"(?<![0-9a-z-]){re.escape(record['ping'])}[ \t]*:[ \t]*([^\r\n]+)",
                    output,
                )
                if match is not None and match.group(1).strip():
                    record["answer"] = match.group(1).strip()
                    record["status"] = "answered"

        self.store.update(apply)

    def wait_once(self, identifier):
        record = self.store.read()["pings"].get(identifier)
        if record is None:
            raise PingError("ping not found")
        with self.thread_lock(record["thread"]):
            self.send(identifier)
            record = self.store.read()["pings"][identifier]
            if record["status"] == "waiting":
                self.refresh(record["thread"])

            def collect(data):
                current = data["pings"][identifier]
                if current["status"] == "answered":
                    current["collected"] = True
                return public_record(current)

            return self.store.update(collect)

    def collect(self, thread):
        thread = self.validate_thread(thread)
        with self.thread_lock(thread):
            records = self.store.read()["pings"]
            for record in records.values():
                if record["thread"] == thread and record["status"] == "unsent":
                    self.send(record["id"])
            self.refresh(thread)

            def take(data):
                answered = []
                for record in sorted(
                    data["pings"].values(), key=lambda item: item["created"]
                ):
                    if (
                        record["thread"] == thread
                        and record["status"] == "answered"
                        and not record["collected"]
                    ):
                        record["collected"] = True
                        answered.append(public_record(record))
                return answered

            return self.store.update(take)

    def callback(self, uid, payload):
        if uid != os.getuid():
            raise PingError("this user may not use the box's ping service")
        action = payload.get("action")
        if action == "create":
            return {
                "record": self.create(payload.get("thread"), payload.get("text")),
                "status": "ok",
            }
        if action == "wait":
            identifier = payload.get("id")
            if not isinstance(identifier, str):
                raise PingError("ping ID must be a string")
            return {"record": self.wait_once(identifier), "status": "ok"}
        if action == "collect":
            return {
                "records": self.collect(payload.get("thread")),
                "status": "ok",
            }
        raise PingError("unknown ping action")


def person_messages(output):
    """The [user] blocks of `t3 thread show`; a block runs to the next line that names a role."""
    kept, speaking = [], False
    for line in output.splitlines():
        role = re.match(r"\s*\[(\w+)\]", line)
        if role is not None:
            speaking = role[1] == "user"
        if speaking:
            kept.append(line)
    return "\n".join(kept)


def normalize_identifier(value):
    if value.startswith("ping-"):
        value = value[5:]
    if re.fullmatch(r"[0-9a-f]{16}", value) is None:
        raise PingError("a ping ID is sixteen lowercase hexadecimal characters")
    return value


def current_thread(named):
    thread = named or os.environ.get("T3CODE_THREAD_ID")
    if not thread:
        raise PingError(
            "this session doesn't know its thread (opencode's never do); ask its person for the ID "
            "they gave to `agent-ping on` and pass it with --thread"
        )
    return thread


def set_mode(configuration, thread, enabled):
    PingService.validate_thread(thread)
    store = Store(configuration["state"], ping_state)

    # Mode changes deliberately write the state directly: a person's terminal can write it, while
    # an agent session's jail cannot write outside its folder and /tmp. The socket has no mode action.
    def change(data):
        state = data["threads"].setdefault(thread, {})
        state["enabled"] = enabled

    store.update(change)


def print_json(value):
    print(json.dumps(value, ensure_ascii=False, sort_keys=True), flush=True)


def follow(configuration, identifier):
    while True:
        response = socket_call(
            configuration["socket"], {"action": "wait", "id": identifier}
        )
        record = response["record"]
        if record["status"] == "answered":
            print_json(record)
            return 0
        time.sleep(POLL_SECONDS)


def run_service(configuration):
    service = PingService(configuration)
    listener = SocketListener(
        configuration["socket"], os.getuid(), service.callback
    )
    run_listeners([listener])


def run_notice_service(configuration):
    service = NoticeService(configuration)
    listeners = [
        service.listener(person, box)
        for person, box in configuration["boxes"].items()
    ]
    run_listeners(listeners)


def client_main(configuration, args):
    if args.command in {"on", "off"}:
        set_mode(configuration, args.thread, args.command == "on")
        print_json({"status": args.command, "thread": args.thread})
        return 0

    if args.command in {"continue", "wait"}:
        text = " ".join(args.text)
        response = socket_call(
            configuration["socket"],
            {"action": "create", "text": text, "thread": current_thread(args.thread)},
        )
        record = response["record"]
        # Printed before waiting too: a session whose command is cut off goes on with `await` and this ID.
        print_json(record)
        if args.command == "continue":
            return 0
        return follow(configuration, record["id"])

    if args.command == "notice":
        socket_call(
            configuration["noticeSocket"],
            {"action": "post", "nonce": uuid.uuid4().hex, "text": args.text},
        )
        return 0

    if args.command == "await":
        return follow(configuration, normalize_identifier(args.id))

    if args.command == "collect":
        response = socket_call(
            configuration["socket"],
            {"action": "collect", "thread": current_thread(args.thread)},
        )
        print_json(response["records"])
        return 0

    raise PingError("unknown command")


def main():
    parser = argparse.ArgumentParser(
        description=(
            "Opt-in Matrix notices for one t3code thread. A person enables a thread "
            "from a t3code terminal; agents use wait, continue and collect."
        )
    )
    parser.add_argument("--config", required=True)
    commands = parser.add_subparsers(dest="command", required=True)

    for name in ("on", "off"):
        command = commands.add_parser(name)
        command.add_argument("thread")

    for name in ("continue", "wait"):
        command = commands.add_parser(name)
        command.add_argument("--thread")
        command.add_argument("text", nargs="+")

    await_command = commands.add_parser("await")
    await_command.add_argument("id")
    commands.add_parser("collect").add_argument("--thread")
    commands.add_parser("notice", help="tell the box's person something, for programs of the box").add_argument("text")
    commands.add_parser("notice-serve")
    commands.add_parser("serve")
    args = parser.parse_args()

    configuration = json.loads(Path(args.config).read_text(encoding="utf-8"))
    if args.command == "notice-serve":
        run_notice_service(configuration)
    elif args.command == "serve":
        run_service(configuration)
    else:
        return client_main(configuration, args)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
    except (MatrixError, OSError, PingError, ValueError) as error:
        print(f"agent-ping: {error}", file=sys.stderr)
        sys.exit(1)
