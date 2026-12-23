#!/usr/bin/env python3
"""Admit agent sessions across every project on one box.

The daemon speaks one JSON object per line over its owner-only Unix socket.
A worker first sends ``hello {project, worker, pid}``. ``want`` replaces its
offer with ``tasks: [{id, role, level, queued, kind}]`` and waits for a grant;
an empty task list withdraws the offer. A grant contains the task and the
role's pool, model, API base and token-file path. ``release {peak_gb?}`` ends
the lease. After reconnecting, ``hold {task, role, kind}`` restores admission
for a session that is already running, without another capacity check.

``rate-limit {pool, retry_after?}`` reports an HTTP 429 from a paid route. It
halves that route's admission cap, down to one, and observes any retry delay.
Runners must distinguish 429 from other failures before reporting it.

The owner edits queue.toml for priorities, memory, project weights and pools,
and roles.toml for role-to-model assignments. Both are reread while running.
A paid pool has ``kind = "paid"``, ``api_base``, ``max`` and an optional
``token`` path. A local pool has only its ``max``: whose request the model
answers next is settled in front of the model itself.
"""

import argparse
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import sys
import threading
import time
import tomllib

GIB = 1024**3
SLUG = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
SCHEDULER_PERIOD = 2.0


class QueueError(Exception):
    pass


def text(value, field, limit=200):
    if (
        not isinstance(value, str)
        or not value
        or len(value) > limit
        or any(ord(character) < 32 or ord(character) == 127 for character in value)
    ):
        raise QueueError(f"{field} must be one nonempty printable string")
    return value


def slug(value, field):
    value = text(value, field, 80)
    if SLUG.fullmatch(value) is None:
        raise QueueError(f"{field} must be lowercase kebab-case")
    return value


def positive_number(value, field, allow_zero=False):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise QueueError(f"{field} must be numeric")
    if not math.isfinite(value) or value < 0 or (value == 0 and not allow_zero):
        raise QueueError(f"{field} is outside its permitted range")
    return value


def positive_integer(value, field, allow_zero=False):
    number = positive_number(value, field, allow_zero)
    if int(number) != number:
        raise QueueError(f"{field} must be an integer")
    return int(number)


def http_url(value, field):
    value = text(value, field, 2000)
    if not value.startswith(("http://", "https://")):
        raise QueueError(f"{field} must be an HTTP(S) URL")
    return value


def memory_limit(value):
    match = re.fullmatch(r"([0-9]+)([KMGT]?)", value)
    if match is None:
        raise QueueError("memoryLimit must be an absolute systemd size")
    amount = int(match.group(1))
    multiplier = {"": 1, "K": 1024, "M": 1024**2, "G": GIB, "T": 1024**4}[
        match.group(2)
    ]
    if amount == 0:
        raise QueueError("memoryLimit must be positive")
    return amount * multiplier


def atomic_write(path, contents):
    path = Path(path)
    temporary = path.with_name(f".{path.name}.{os.getpid()}.{threading.get_ident()}.tmp")
    try:
        with temporary.open("w", encoding="utf-8") as stream:
            stream.write(contents)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


def save_json(path, value):
    atomic_write(path, json.dumps(value, sort_keys=True) + "\n")


def load_json(path, default):
    try:
        with Path(path).open(encoding="utf-8") as stream:
            return json.load(stream)
    except FileNotFoundError:
        return default
    except (OSError, UnicodeError, ValueError) as error:
        raise QueueError(f"cannot read state from {path}: {error}") from error


def pid_identity(pid):
    try:
        raw = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8")
        fields = raw.rsplit(") ", 1)[1].split()
        return int(fields[19])
    except (OSError, IndexError, ValueError) as error:
        raise QueueError(f"worker process {pid} is not running") from error


def process_tree_usage(pid, expected_start):
    processes = {}
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            raw = (entry / "stat").read_text(encoding="utf-8")
            fields = raw.rsplit(") ", 1)[1].split()
            processes[int(entry.name)] = (int(fields[1]), int(fields[19]))
        except (OSError, IndexError, ValueError):
            continue
    if processes.get(pid, (None, None))[1] != expected_start:
        return None

    descendants = {pid}
    changed = True
    while changed:
        changed = False
        for child, (parent, _) in processes.items():
            if parent in descendants and child not in descendants:
                descendants.add(child)
                changed = True

    total = 0
    for process in descendants:
        try:
            status = (Path("/proc") / str(process) / "status").read_text(
                encoding="utf-8"
            )
        except OSError:
            continue
        for line in status.splitlines():
            if line.startswith(("RssAnon:", "RssShmem:")):
                total += int(line.split()[1]) * 1024
    return total


def load_configuration(runtime):
    try:
        with open(runtime["queue"], "rb") as stream:
            queue = tomllib.load(stream)
        with open(runtime["roles"], "rb") as stream:
            role_document = tomllib.load(stream)
    except (OSError, tomllib.TOMLDecodeError) as error:
        raise QueueError(f"cannot load queue configuration: {error}") from error

    levels = queue.get("levels")
    if (
        not isinstance(levels, list)
        or not levels
        or len(set(levels)) != len(levels)
    ):
        raise QueueError("levels must be a nonempty list of unique names")
    for level in levels:
        slug(level, "priority level")

    memory = queue.get("memory", {})
    memory = {
        "reserve": int(
            positive_number(memory.get("reserve_gb"), "memory.reserve_gb", True) * GIB
        ),
        "default": int(
            positive_number(memory.get("default_gb"), "memory.default_gb") * GIB
        ),
        "history": positive_integer(memory.get("history"), "memory.history"),
    }

    projects = {}
    for project, settings in queue.get("projects", {}).items():
        slug(project, "project")
        projects[project] = positive_number(
            settings.get("weight"), f"projects.{project}.weight"
        )

    pools = {}
    for name, settings in queue.get("pools", {}).items():
        slug(name, "pool")
        kind = settings.get("kind")
        if kind not in {"local", "paid"}:
            raise QueueError(f"pools.{name}.kind must be local or paid")
        pool = {
            "kind": kind,
            "api_base": http_url(settings.get("api_base"), f"pools.{name}.api_base"),
            "max": positive_integer(settings.get("max"), f"pools.{name}.max"),
            "token": settings.get("token"),
        }
        if pool["token"] is not None:
            pool["token"] = text(pool["token"], f"pools.{name}.token", 4096)
        pools[name] = pool

    roles = {}
    for role, settings in role_document.items():
        slug(role, "role")
        pool = settings.get("pool")
        if pool not in pools:
            raise QueueError(f"role {role} names unknown pool {pool}")
        roles[role] = {
            "pool": pool,
            "model": text(settings.get("model"), f"roles.{role}.model"),
        }
    if not roles:
        raise QueueError("at least one role must be configured")
    return {
        "levels": levels,
        "memory": memory,
        "projects": projects,
        "pools": pools,
        "roles": roles,
    }


class QueueDaemon:
    def __init__(self, runtime):
        self.runtime = runtime
        self.state = Path(runtime["state"])
        self.socket_path = Path(runtime["socket"])
        self.limit = memory_limit(runtime["memoryLimit"])
        self.condition = threading.Condition()
        self.workers = {}
        self.leases = {}
        self.memory_current = 0
        self.memory_error = None
        self.config_error = None
        self.stopping = False
        self.server = None
        self.config = load_configuration(runtime)
        self.stamp = self.configuration_stamp()
        self.estimates = load_json(self.state / "estimates.json", {})
        self.paid = load_json(self.state / "paid.json", {})
        self.restore_leases()
        self.reconcile_paid()

    def configuration_stamp(self):
        try:
            return tuple(
                (Path(self.runtime[name]).stat().st_mtime_ns, Path(self.runtime[name]).stat().st_size)
                for name in ("queue", "roles")
            )
        except OSError as error:
            raise QueueError(f"cannot stat queue configuration: {error}") from error

    def reload_configuration(self):
        try:
            stamp = self.configuration_stamp()
        except QueueError as error:
            self.config_error = str(error)
            return
        if stamp == self.stamp:
            return
        self.stamp = stamp
        try:
            self.config = load_configuration(self.runtime)
        except QueueError as error:
            self.config_error = str(error)
            return
        self.config_error = None
        self.reconcile_paid()

    def reconcile_paid(self):
        for name, pool in self.config["pools"].items():
            if pool["kind"] != "paid":
                continue
            state = self.paid.setdefault(name, {"cap": pool["max"], "retry_until": 0})
            state["cap"] = min(
                positive_integer(state.get("cap"), f"paid.{name}.cap"), pool["max"]
            )
            state["retry_until"] = positive_number(
                state.get("retry_until", 0), f"paid.{name}.retry_until", True
            )
        self.paid = {
            name: state
            for name, state in self.paid.items()
            if name in self.config["pools"]
            and self.config["pools"][name]["kind"] == "paid"
        }

    def lease_key(self, worker, task):
        return f"{worker}\0{task}"

    def restore_leases(self):
        stored = load_json(self.state / "leases.json", [])
        if not isinstance(stored, list):
            raise QueueError("leases.json must contain a list")
        for lease in stored:
            try:
                pid = positive_integer(lease["pid"], "lease pid")
                start = positive_integer(lease["pid_start"], "lease pid_start")
                if pid_identity(pid) != start:
                    continue
                lease["connected"] = False
                lease["observed"] = 0
                lease["peak"] = int(lease.get("peak", 0))
                self.leases[self.lease_key(lease["worker"], lease["task"])] = lease
            except (KeyError, QueueError, TypeError, ValueError):
                continue
        self.save_leases()

    def save_leases(self):
        public = []
        for lease in self.leases.values():
            public.append(
                {
                    key: value
                    for key, value in lease.items()
                    if key not in {"connected", "observed"}
                }
            )
        save_json(self.state / "leases.json", public)

    def sample_memory(self):
        try:
            current = Path(self.runtime["memoryCurrent"])
            # The kernel gives file cache back when a program needs the memory, so it counts as free.
            stat = dict(
                line.split() for line in (current.parent / "memory.stat").read_text(encoding="utf-8").splitlines()
            )
            cache = sum(int(stat[key]) for key in ("active_file", "inactive_file", "slab_reclaimable"))
            self.memory_current = max(0, int(current.read_text(encoding="utf-8")) - cache)
            self.memory_error = None
        except (KeyError, OSError, ValueError) as error:
            self.memory_error = str(error)

        dead = []
        for key, lease in self.leases.items():
            observed = process_tree_usage(lease["pid"], lease["pid_start"])
            if observed is None:
                if not lease["connected"]:
                    dead.append(key)
                continue
            lease["observed"] = observed
            lease["peak"] = max(lease.get("peak", 0), observed)
        for key in dead:
            self.end_lease(self.leases[key], "worker-exited")

    def available_memory(self):
        if self.memory_error is not None:
            return -1
        unobserved = sum(
            max(0, lease["estimate"] - lease.get("observed", 0))
            for lease in self.leases.values()
        )
        return (
            self.limit
            - self.memory_current
            - self.config["memory"]["reserve"]
            - unobserved
        )

    def estimate(self, project, pool, kind):
        key = f"{project}/{pool}/{kind}"
        seen = self.estimates.get(key, [])
        history = self.config["memory"]["history"]
        if len(seen) >= 3:
            return int(max(seen[-history:]) * GIB)
        return self.config["memory"]["default"]

    def learn(self, lease):
        peak = max(lease.get("peak", 0), lease.get("observed", 0))
        if peak <= 0:
            return
        key = f"{lease['project']}/{lease['pool']}/{lease['kind']}"
        seen = self.estimates.setdefault(key, [])
        seen.append(round(peak / GIB, 2))
        del seen[:-50]
        save_json(self.state / "estimates.json", self.estimates)

    def end_lease(self, lease, reason):
        key = self.lease_key(lease["worker"], lease["task"])
        if self.leases.get(key) is not lease:
            return
        self.learn(lease)
        del self.leases[key]
        self.save_leases()
        self.record(
            {
                "event": "release",
                "kind": lease["kind"],
                "pool": lease["pool"],
                "project": lease["project"],
                "reason": reason,
                "task": lease["task"],
            }
        )

    def record(self, event):
        event["time"] = time.time()
        with (self.state / "events.jsonl").open("a", encoding="utf-8") as stream:
            stream.write(json.dumps(event, sort_keys=True) + "\n")

    def grant_for(self, lease):
        pool = self.config["pools"][lease["pool"]]
        return {
            "api_base": pool["api_base"],
            "kind": lease["kind"],
            "model": lease["model"],
            "pool": lease["pool"],
            "role": lease["role"],
            "task": lease["task"],
            "token_path": pool["token"],
        }

    def normalise_tasks(self, worker, tasks):
        if not isinstance(tasks, list):
            raise QueueError("want.tasks must be a list")
        normalised = []
        for task in tasks:
            if not isinstance(task, dict):
                raise QueueError("each offered task must be an object")
            role = task.get("role", task.get("pool"))
            level = task.get("level", "normal")
            if level not in self.config["levels"]:
                raise QueueError(f"unknown priority level {level}")
            queued = task.get("queued", time.time())
            positive_number(queued, "task queued", True)
            normalised.append(
                {
                    "id": text(task.get("id"), "task id"),
                    "kind": text(task.get("kind", "session"), "task kind"),
                    "level": level,
                    "queued": float(queued),
                    "role": slug(role, "task role"),
                }
            )
        return normalised

    def can_admit(self, pool_name):
        pool = self.config["pools"][pool_name]
        active = sum(lease["pool"] == pool_name for lease in self.leases.values())
        if active >= pool["max"]:
            return False
        if pool["kind"] == "paid":
            state = self.paid[pool_name]
            return active < state["cap"] and time.time() >= state["retry_until"]
        return True

    def admit(self):
        candidates = []
        for worker in self.workers.values():
            if worker["lease"] is not None:
                continue
            worker["error"] = None
            for task in worker["offer"]:
                assignment = self.config["roles"].get(task["role"])
                if assignment is None:
                    worker["error"] = f"unknown role {task['role']}"
                    continue
                candidates.append((worker, task, assignment))

        while candidates:
            active_projects = {}
            for lease in self.leases.values():
                active_projects[lease["project"]] = (
                    active_projects.get(lease["project"], 0) + 1
                )
            available = self.available_memory()
            admissible = []
            for candidate in candidates:
                worker, task, assignment = candidate
                pool = assignment["pool"]
                estimate = self.estimate(worker["project"], pool, task["kind"])
                if estimate > available:
                    continue
                if self.can_admit(pool):
                    admissible.append((candidate, estimate))
            if not admissible:
                return

            def order(item):
                (worker, task, assignment), _ = item
                weight = self.config["projects"].get(worker["project"], 1)
                return (
                    self.config["levels"].index(task["level"]),
                    active_projects.get(worker["project"], 0) / weight,
                    task["queued"],
                    worker["project"],
                    worker["name"],
                    task["id"],
                )

            (worker, task, assignment), estimate = min(admissible, key=order)
            lease = {
                "connected": True,
                "estimate": estimate,
                "kind": task["kind"],
                "model": assignment["model"],
                "observed": 0,
                "peak": 0,
                "pid": worker["pid"],
                "pid_start": worker["pid_start"],
                "pool": assignment["pool"],
                "project": worker["project"],
                "queued": task["queued"],
                "role": task["role"],
                "started": time.time(),
                "task": task["id"],
                "worker": worker["name"],
            }
            self.leases[self.lease_key(worker["name"], task["id"])] = lease
            worker["lease"] = lease
            worker["offer"] = []
            self.save_leases()
            self.record(
                {
                    "event": "grant",
                    "kind": lease["kind"],
                    "pool": lease["pool"],
                    "project": lease["project"],
                    "role": lease["role"],
                    "task": lease["task"],
                }
            )
            candidates = [
                candidate for candidate in candidates if candidate[0] is not worker
            ]
            self.condition.notify_all()

    def scheduler(self):
        while not self.stopping:
            with self.condition:
                try:
                    self.reload_configuration()
                    self.sample_memory()
                except (OSError, QueueError, ValueError) as error:
                    self.config_error = str(error)
            with self.condition:
                try:
                    self.restore_caps()
                    self.admit()
                except (KeyError, OSError, QueueError, ValueError) as error:
                    self.config_error = str(error)
                self.condition.notify_all()
            self.condition.acquire()
            self.condition.wait(SCHEDULER_PERIOD)
            self.condition.release()

    def status(self):
        return {
            "config_error": self.config_error,
            "memory": {
                "available_bytes": self.available_memory(),
                "current_bytes": self.memory_current,
                "error": self.memory_error,
                "limit_bytes": self.limit,
                "reserve_bytes": self.config["memory"]["reserve"],
            },
            "offers": [
                {
                    "project": worker["project"],
                    "tasks": worker["offer"],
                    "worker": worker["name"],
                    **(
                        {"error": worker["error"]} if worker["error"] else {}
                    ),
                }
                for worker in self.workers.values()
                if worker["offer"]
            ],
            "pools": {
                name: {
                    "active": sum(
                        lease["pool"] == name for lease in self.leases.values()
                    ),
                    "kind": pool["kind"],
                    "max": pool["max"],
                    **(self.paid[name] if pool["kind"] == "paid" else {}),
                }
                for name, pool in self.config["pools"].items()
            },
            "roles": self.config["roles"],
            "sessions": [
                {
                    "connected": lease["connected"],
                    "kind": lease["kind"],
                    "model": lease["model"],
                    "peak_gb": round(lease.get("peak", 0) / GIB, 3),
                    "pool": lease["pool"],
                    "project": lease["project"],
                    "role": lease["role"],
                    "started": lease["started"],
                    "task": lease["task"],
                    "worker": lease["worker"],
                }
                for lease in self.leases.values()
            ],
        }

    def restore_caps(self):
        """A quarter of an hour without a refusal gives a paid route one more place back."""
        for name, state in self.paid.items():
            limit = self.config["pools"].get(name, {}).get("max", 0)
            if state["cap"] < limit and time.time() >= state.get("reported", 0) + 900:
                state["cap"] += 1
                state["reported"] = time.time()
                save_json(self.state / "paid.json", self.paid)

    def rate_limit(self, pool_name, retry_after):
        slug(pool_name, "pool")
        pool = self.config["pools"].get(pool_name)
        if pool is None or pool["kind"] != "paid":
            raise QueueError("rate-limit reports name a configured paid pool")
        retry_after = positive_number(retry_after, "retry_after", True)
        state = self.paid[pool_name]
        state["cap"] = max(1, state["cap"] // 2)
        state["reported"] = time.time()
        state["retry_until"] = max(
            state["retry_until"], time.time() + retry_after
        )
        save_json(self.state / "paid.json", self.paid)
        self.record(
            {
                "event": "rate-limit",
                "cap": state["cap"],
                "pool": pool_name,
                "retry_after": retry_after,
            }
        )
        self.condition.notify_all()
        return dict(state)

    def hold(self, worker, message):
        if worker["lease"] is not None:
            raise QueueError("this worker already holds a lease")
        task_id = text(message.get("task"), "task id")
        role = slug(message.get("role", message.get("pool")), "task role")
        assignment = self.config["roles"].get(role)
        if assignment is None:
            raise QueueError(f"unknown role {role}")
        key = self.lease_key(worker["name"], task_id)
        lease = self.leases.get(key)
        if lease is None:
            kind = text(message.get("kind", "session"), "task kind")
            lease = {
                "estimate": self.estimate(worker["project"], assignment["pool"], kind),
                "kind": kind,
                "model": assignment["model"],
                "peak": 0,
                "pid": worker["pid"],
                "pid_start": worker["pid_start"],
                "pool": assignment["pool"],
                "project": worker["project"],
                "queued": time.time(),
                "role": role,
                "started": time.time(),
                "task": task_id,
                "worker": worker["name"],
            }
            self.leases[key] = lease
        lease["connected"] = True
        lease["observed"] = 0
        worker["lease"] = lease
        self.save_leases()
        return self.grant_for(lease)

    def release(self, worker, message):
        lease = worker["lease"]
        if lease is None:
            return False
        reported = message.get("peak_gb")
        if reported is not None:
            peak = positive_number(reported, "peak_gb", True)
            lease["peak"] = max(lease.get("peak", 0), int(peak * GIB))
        worker["lease"] = None
        self.end_lease(lease, "released")
        self.condition.notify_all()
        return True

    def serve_client(self, connection):
        worker = None
        stream = connection.makefile("r", encoding="utf-8")

        def send(value):
            connection.sendall((json.dumps(value, sort_keys=True) + "\n").encode())

        try:
            while not self.stopping:
                raw = stream.readline(1024 * 1024)
                if not raw:
                    break
                try:
                    message = json.loads(raw)
                    if not isinstance(message, dict):
                        raise QueueError("a request must be a JSON object")
                    command = message.get("command")
                    with self.condition:
                        if command == "status":
                            send({"status": self.status()})
                            continue
                        if command == "rate-limit":
                            state = self.rate_limit(
                                message.get("pool"), message.get("retry_after", 0)
                            )
                            send({"ok": True, "pool": state})
                            continue
                        if command == "hello":
                            if worker is not None:
                                raise QueueError("hello was already sent")
                            project = slug(message.get("project"), "project")
                            name = slug(message.get("worker"), "worker")
                            pid = positive_integer(message.get("pid"), "pid")
                            if name in self.workers:
                                raise QueueError(f"worker {name} is already connected")
                            worker = {
                                "error": None,
                                "lease": None,
                                "name": name,
                                "offer": [],
                                "pid": pid,
                                "pid_start": pid_identity(pid),
                                "project": project,
                            }
                            self.workers[name] = worker
                            send({"ok": True})
                            continue
                        if worker is None:
                            raise QueueError("hello must be the first worker request")
                        if command == "want":
                            if worker["lease"] is not None:
                                send({"grant": self.grant_for(worker["lease"])})
                                continue
                            worker["offer"] = self.normalise_tasks(
                                worker, message.get("tasks", [])
                            )
                            wait = positive_number(
                                message.get("wait", 60), "wait", True
                            )
                            deadline = time.monotonic() + wait
                            self.condition.notify_all()
                            while (
                                worker["lease"] is None
                                and worker["offer"]
                                and not self.stopping
                            ):
                                remaining = deadline - time.monotonic()
                                if remaining <= 0:
                                    break
                                self.condition.wait(remaining)
                            send(
                                {
                                    "grant": (
                                        self.grant_for(worker["lease"])
                                        if worker["lease"] is not None
                                        else None
                                    )
                                }
                            )
                            continue
                        if command == "hold":
                            send({"grant": self.hold(worker, message)})
                            continue
                        if command == "release":
                            send({"released": self.release(worker, message)})
                            continue
                        raise QueueError(f"unknown command {command}")
                except (QueueError, ValueError, TypeError) as error:
                    send({"error": str(error)})
        except (BrokenPipeError, ConnectionError, OSError, UnicodeError):
            pass
        finally:
            with self.condition:
                if worker is not None:
                    self.workers.pop(worker["name"], None)
                    if worker["lease"] is not None:
                        self.end_lease(worker["lease"], "dropped")
                    self.condition.notify_all()
            stream.close()
            connection.close()

    def stop(self, *_):
        self.stopping = True
        with self.condition:
            self.condition.notify_all()
        if self.server is not None:
            self.server.close()

    def serve(self):
        self.socket_path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        if self.socket_path.exists():
            self.socket_path.unlink()
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.settimeout(1)
        self.server.bind(str(self.socket_path))
        os.chmod(self.socket_path, 0o600)
        self.server.listen()
        signal.signal(signal.SIGTERM, self.stop)
        signal.signal(signal.SIGINT, self.stop)
        threading.Thread(target=self.scheduler, daemon=True).start()
        try:
            while not self.stopping:
                try:
                    connection, _ = self.server.accept()
                except socket.timeout:
                    continue
                except OSError:
                    break
                threading.Thread(
                    target=self.serve_client, args=(connection,), daemon=True
                ).start()
        finally:
            self.stop()
            with self.condition:
                self.save_leases()
            self.server.close()
            if self.socket_path.exists():
                self.socket_path.unlink()


class Client:
    """One worker connection. Reconnect and use hold() for a running session."""

    def __init__(self, project, worker, pid=None, socket_path=None):
        self.socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.socket.connect(
            str(
                socket_path
                or os.environ.get("BOXQ_SOCKET")
                or Path.home() / ".local/state/boxq/boxq.sock"
            )
        )
        self.stream = self.socket.makefile("rwb")
        self.call(
            {
                "command": "hello",
                "pid": pid or os.getpid(),
                "project": project,
                "worker": worker,
            }
        )

    def call(self, message, timeout=None):
        self.socket.settimeout(timeout)
        self.stream.write((json.dumps(message) + "\n").encode())
        self.stream.flush()
        raw = self.stream.readline()
        if not raw:
            raise QueueError("the queue closed the connection")
        response = json.loads(raw)
        if response.get("error"):
            raise QueueError(response["error"])
        return response

    def want(self, tasks, wait=60):
        response = self.call(
            {"command": "want", "tasks": tasks, "wait": wait}, wait + 10
        )
        return response["grant"]

    def hold(self, task, role, kind="session"):
        return self.call(
            {
                "command": "hold",
                "kind": kind,
                "role": role,
                "task": task,
            }
        )["grant"]

    def release(self, peak_gb=None):
        message = {"command": "release"}
        if peak_gb is not None:
            message["peak_gb"] = peak_gb
        return self.call(message)["released"]

    def close(self):
        self.stream.close()
        self.socket.close()


def single_request(socket_path, message):
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.settimeout(15)
    client.connect(str(socket_path))
    with client:
        client.sendall((json.dumps(message) + "\n").encode())
        buffer = b""
        while not buffer.endswith(b"\n"):
            piece = client.recv(65536)
            if not piece:
                raise QueueError("the queue closed the connection")
            buffer += piece
    response = json.loads(buffer)
    if response.get("error"):
        raise QueueError(response["error"])
    return response


def install(runtime):
    memory_limit(runtime["memoryLimit"])
    state = Path(runtime["state"])
    state.mkdir(parents=True, exist_ok=True, mode=0o700)
    for name in ("queue", "roles"):
        destination = Path(runtime[name])
        destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        if not destination.exists():
            shutil.copyfile(runtime["defaults"][name], destination)
            destination.chmod(0o600)
    load_configuration(runtime)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path)
    parser.add_argument(
        "--socket",
        type=Path,
        default=Path(
            os.environ.get(
                "BOXQ_SOCKET", Path.home() / ".local/state/boxq/boxq.sock"
            )
        ),
    )
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("serve")
    commands.add_parser("install")
    commands.add_parser("status")
    limited = commands.add_parser("rate-limit")
    limited.add_argument("pool")
    limited.add_argument("--retry-after", type=float, default=0)
    arguments = parser.parse_args()

    if arguments.action in {"serve", "install"}:
        if arguments.config is None:
            raise QueueError(f"{arguments.action} requires --config")
        runtime = json.loads(arguments.config.read_text(encoding="utf-8"))
        if arguments.action == "install":
            install(runtime)
            return 0
        QueueDaemon(runtime).serve()
        return 0

    if arguments.action == "status":
        response = single_request(arguments.socket, {"command": "status"})
        print(json.dumps(response["status"], indent=2, sort_keys=True))
        return 0
    response = single_request(
        arguments.socket,
        {
            "command": "rate-limit",
            "pool": arguments.pool,
            "retry_after": arguments.retry_after,
        },
    )
    print(json.dumps(response["pool"], sort_keys=True))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (QueueError, OSError, ValueError) as error:
        print(f"boxq: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
