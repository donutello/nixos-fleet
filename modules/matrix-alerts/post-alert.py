import argparse
import csv
import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

RECOVERED_AFTER_S = 3600
FULL_CLEAR_PERCENT = 85.0
FULL_RAISE_PERCENT = 90.0
HTTP_TIMEOUT_SECONDS = 10
MAX_REPORTED_LIMIT_C = 120.0
RETRY_SECONDS = 90.0
TEMPERATURE_CLEAR_DROP_C = 5.0


def run_command(arguments):
    return subprocess.run(
        arguments,
        capture_output=True,
        check=False,
        errors="replace",
        text=True,
    )


def format_celsius(value):
    return f"{value:.1f}".rstrip("0").rstrip(".")


def parse_celsius(value):
    if value is None:
        return None
    match = re.search(r"-?\d+(?:\.\d+)?", str(value))
    return float(match.group()) if match else None


def pci_key(value):
    match = re.fullmatch(
        r"(?:([0-9a-fA-F]+):)?([0-9a-fA-F]+):([0-9a-fA-F]+)\.([0-9a-fA-F])",
        value.strip(),
    )
    if not match:
        raise ValueError(f"invalid PCI address: {value}")
    domain, bus, device, function = match.groups()
    return (
        int(domain or "0", 16),
        int(bus, 16),
        int(device, 16),
        int(function, 16),
    )


def pci_sysfs_path(value):
    domain, bus, device, function = pci_key(value)
    return Path(f"/sys/bus/pci/devices/{domain:04x}:{bus:02x}:{device:02x}.{function}")


class MatrixError(Exception):
    def __init__(self, message, retry_after=None):
        super().__init__(message)
        self.retry_after = retry_after


class Alerter:
    def __init__(self, args):
        self.homeserver = args.homeserver.rstrip("/")
        self.host = args.host_name
        self.room = args.room
        self.state_dir = args.state_dir
        self.token_file = args.token_file
        self.lock_file = None
        self.state = None

    def __enter__(self):
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.state_dir.chmod(0o700)
        self.lock_file = (self.state_dir / "lock").open("a+")
        (self.state_dir / "lock").chmod(0o600)
        fcntl.flock(self.lock_file.fileno(), fcntl.LOCK_EX)
        try:
            self.state = json.loads((self.state_dir / "state.json").read_text())
        except FileNotFoundError:
            self.state = {}
        self.state.setdefault("alerts", {})
        self.state.setdefault("observations", {})
        return self

    def __exit__(self, exc_type, exc_value, traceback):
        self._write_state()
        fcntl.flock(self.lock_file.fileno(), fcntl.LOCK_UN)
        self.lock_file.close()
        return False

    def _write_state(self):
        temporary = self.state_dir / "state.json.tmp"
        with temporary.open("w") as stream:
            temporary.chmod(0o600)
            json.dump(self.state, stream, indent=2, sort_keys=True)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, self.state_dir / "state.json")

    def clear(self, key):
        if self.state["alerts"].pop(key, None) is not None:
            self._write_state()

    def clear_prefix(self, prefix):
        for key in list(self.state["alerts"]):
            if key.startswith(prefix):
                self.clear(key)

    def raise_alert(self, key, message):
        entry = self.state["alerts"].get(key)
        if entry is not None and entry.get("sent"):
            return True
        if entry is None:
            entry = {
                "message": message,
                "sent": False,
                # Persisting the transaction before the first request also covers a lost response.
                "transaction": uuid.uuid4().hex,
            }
            self.state["alerts"][key] = entry
            self._write_state()
        return self._post(entry)

    def event(self, key, message):
        entry = self.state["alerts"].get(key)
        if entry is not None and not entry.get("sent"):
            return self._post(entry)
        self.clear(key)
        return self.raise_alert(key, message)

    def _request(self, method, path, token, body):
        request = urllib.request.Request(
            f"{self.homeserver}{path}",
            data=json.dumps(body).encode(),
            headers={
                "Authorization": f"Bearer {token}",
                "Content-Type": "application/json",
            },
            method=method,
        )
        try:
            with urllib.request.urlopen(request, timeout=HTTP_TIMEOUT_SECONDS) as response:
                return json.loads(response.read())
        except urllib.error.HTTPError as error:
            response_body = error.read().decode("utf-8", errors="replace")
            retry_after = None
            header = error.headers.get("Retry-After")
            if header:
                try:
                    retry_after = float(header)
                except ValueError:
                    pass
            if retry_after is None:
                try:
                    retry_after = (
                        float(json.loads(response_body)["retry_after_ms"]) / 1000
                    )
                except (KeyError, TypeError, ValueError, json.JSONDecodeError):
                    pass
            raise MatrixError(
                f"HTTP {error.code}: {response_body}", retry_after=retry_after
            ) from error

    def _join(self, token):
        alias = urllib.parse.quote(self.room, safe="")
        response = self._request(
            "POST", f"/_matrix/client/v3/join/{alias}", token, {}
        )
        return response["room_id"]

    def _send(self, token, room_id, transaction, message):
        room = urllib.parse.quote(room_id, safe="")
        txn = urllib.parse.quote(transaction, safe="")
        return self._request(
            "PUT",
            f"/_matrix/client/v3/rooms/{room}/send/m.room.message/{txn}",
            token,
            {"body": message, "msgtype": "m.text"},
        )

    def _post(self, entry):
        try:
            token = self.token_file.read_text().strip()
            if not token:
                raise ValueError("the alert-bot token file is empty")
        except (OSError, ValueError) as error:
            print(f"{entry['message']}\nMatrix delivery failed: {error}", file=sys.stderr)
            return False

        deadline = time.monotonic() + RETRY_SECONDS
        delay = 1.0
        last_error = "no attempt was made"
        while True:
            try:
                room_id = self._join(token)
                response = self._send(
                    token, room_id, entry["transaction"], entry["message"]
                )
                entry["event_id"] = response["event_id"]
                entry["sent"] = True
                self._write_state()
                return True
            except Exception as error:
                # A lost response is indistinguishable from a lost request; the same PUT must be repeated.
                last_error = str(error) or error.__class__.__name__
                retry_after = getattr(error, "retry_after", None)

            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            if retry_after is not None:
                delay = max(delay, retry_after)
            time.sleep(min(delay, remaining))
            delay = min(delay * 2, 8.0)

        print(
            f"{entry['message']}\nMatrix delivery failed; last reply: {last_error}",
            file=sys.stderr,
        )
        return False


def check_temperature(alerter, key, label, current, limit):
    if limit is None or not 0 < limit <= MAX_REPORTED_LIMIT_C:
        return
    state_key = f"temperature:{key}"
    if current > limit:
        alerter.raise_alert(
            state_key,
            f"{alerter.host}: {label} temperature is {format_celsius(current)} °C, "
            f"above its {format_celsius(limit)} °C limit",
        )
    elif current <= limit - TEMPERATURE_CLEAR_DROP_C:
        alerter.clear(state_key)


def check_fullness(alerter, key, label, percent):
    state_key = f"full:{key}"
    if percent > FULL_RAISE_PERCENT:
        alerter.raise_alert(
            state_key,
            f"{alerter.host}: {label} is {percent:.1f}% full, above 90%",
        )
    elif percent < FULL_CLEAR_PERCENT:
        alerter.clear(state_key)


def service_log(unit):
    result = run_command(
        ["journalctl", "--unit", unit, "--output=cat", "--no-pager", "-n", "20"]
    )
    if result.returncode == 0:
        return result.stdout.strip()
    return result.stderr.strip() or "journalctl could not read the unit's log"


def unit_failed(alerter, unit):
    if unit.startswith(("alert-failed@", "alert-succeeded@")):
        return True
    message = f"{alerter.host}: {unit} failed"
    log = service_log(unit)
    if log:
        message = f"{message}\n{log}"
    return alerter.raise_alert(f"service:{unit}", message)


def recover_services(alerter):
    for key in list(alerter.state["alerts"]):
        if not key.startswith("service:"):
            continue
        unit = key.removeprefix("service:")
        result = run_command(
            [
                "systemctl",
                "show",
                unit,
                "--property=ActiveState,ActiveEnterTimestampMonotonic",
                "--no-pager",
            ]
        )
        if result.returncode != 0:
            continue
        properties = dict(
            line.split("=", 1)
            for line in result.stdout.splitlines()
            if "=" in line
        )
        # A service in a restart loop is active between two crashes. One that ends by itself reports its success through OnSuccess=.
        since = int(properties.get("ActiveEnterTimestampMonotonic") or 0) / 1_000_000
        if (
            properties.get("ActiveState") == "active"
            and time.clock_gettime(time.CLOCK_MONOTONIC) - since >= RECOVERED_AFTER_S
        ):
            alerter.clear(key)


def read_millidegrees(path):
    try:
        return int(path.read_text().strip()) / 1000
    except (OSError, ValueError):
        return None


def check_hwmon(alerter):
    for chip in sorted(Path("/sys/class/hwmon").glob("hwmon*")):
        try:
            chip_name = (chip / "name").read_text().strip()
        except OSError:
            continue
        device = Path(os.path.realpath(chip / "device")).name
        for sensor in sorted(chip.glob("temp*_input")):
            stem = sensor.name.removesuffix("_input")
            try:
                label = (chip / f"{stem}_label").read_text().strip()
            except OSError:
                label = ""

            if chip_name == "coretemp" and label.startswith("Package id"):
                name = f"CPU {label}"
                limit = 95
            elif chip_name == "k10temp" and label == "Tctl":
                name = "CPU"
                limit = 95
            elif chip_name == "nvme" and label == "Composite":
                name = f"NVMe {device}"
                limit = 82
            elif chip_name == "drivetemp" and sensor.name == "temp1_input":
                name = f"SATA disk {device}"
                limit = 55
            else:
                continue

            # Sleeping disks and disappearing devices reject reads; neither is a temperature reading.
            current = read_millidegrees(sensor)
            if current is not None:
                identity = f"{chip_name}:{device}:{stem}:{label}"
                check_temperature(alerter, f"hwmon:{identity}", name, current, limit)


def nvidia_rows():
    if shutil.which("nvidia-smi") is None:
        raise RuntimeError("nvidia-smi is not available")
    result = run_command(
        [
            "nvidia-smi",
            "--query-gpu=index,pci.bus_id,temperature.gpu,temperature.memory",
            "--format=csv,noheader,nounits",
        ]
    )
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or "nvidia-smi failed")
    rows = {}
    for values in csv.reader(result.stdout.splitlines()):
        if len(values) != 4:
            continue
        index, bus, core, memory = (value.strip() for value in values)
        rows[pci_key(bus)] = {
            "core": parse_celsius(core),
            "index": int(index),
            "memory": parse_celsius(memory),
        }
    return rows


def nvidia_limits():
    result = run_command(["nvidia-smi", "-q", "-d", "TEMPERATURE"])
    if result.returncode != 0:
        return {}
    limits = {}
    current = None
    for line in result.stdout.splitlines():
        header = re.match(r"^GPU\s+([0-9A-Fa-f:.]+)\s*$", line)
        if header:
            current = pci_key(header.group(1))
            limits[current] = {}
        elif current is not None and ":" in line:
            key, value = line.split(":", 1)
            limits[current][key.strip()] = value.strip()
    return limits


def gpu_temperature_rows():
    if shutil.which("gpu-temps") is None:
        return {}
    result = run_command(["gpu-temps"])
    if result.returncode != 0:
        return {}
    rows = {}
    for line in result.stdout.splitlines():
        fields = line.split()
        if len(fields) >= 3 and fields[0].isdigit():
            rows[int(fields[0])] = {
                "core": parse_celsius(fields[1]),
                "memory": parse_celsius(fields[2]),
            }
    return rows


def clear_card_readings(alerter, name):
    alerter.clear(f"card:{name}:memory-sensor")
    alerter.clear(f"temperature:card:{name}:core")
    alerter.clear(f"temperature:card:{name}:memory")


def check_nvidia_cards(alerter, cards):
    try:
        rows = nvidia_rows()
    except (RuntimeError, ValueError) as error:
        detail = str(error).strip() or error.__class__.__name__
        for name in cards:
            alerter.raise_alert(
                f"card:{name}:read",
                f"{alerter.host}: {name} card can't be read: {detail}",
            )
        return

    limits = nvidia_limits()
    register_rows = gpu_temperature_rows()
    memory_seen = alerter.state["observations"].setdefault("memorySensors", {})

    for name, card in cards.items():
        address = pci_key(card["pciAddress"])
        row = rows.get(address)
        if row is None:
            alerter.raise_alert(
                f"card:{name}:read", f"{alerter.host}: {name} card is missing"
            )
            clear_card_readings(alerter, name)
            continue

        card_limits = limits.get(address, {})
        core_limit = card["coreLimit"]
        if core_limit is None:
            core_limit = parse_celsius(card_limits.get("GPU Max Operating Temp"))
        if row["core"] is None:
            alerter.raise_alert(
                f"card:{name}:read",
                f"{alerter.host}: {name} card's core temperature can't be read",
            )
        else:
            alerter.clear(f"card:{name}:read")
            check_temperature(
                alerter,
                f"card:{name}:core",
                f"{name} card core",
                row["core"],
                core_limit,
            )

        if not card["expectMemory"]:
            continue
        register_row = register_rows.get(row["index"], {})
        memory = register_row.get("memory", row["memory"])
        if memory is None:
            if memory_seen.get(name):
                alerter.raise_alert(
                    f"card:{name}:memory-sensor",
                    f"{alerter.host}: {name} card's memory sensor stopped answering",
                )
            continue

        memory_seen[name] = True
        alerter.clear(f"card:{name}:memory-sensor")
        memory_limit = card["memoryLimit"]
        if memory_limit is None:
            memory_limit = parse_celsius(
                card_limits.get("Memory Max Operating Temp")
                or card_limits.get("Memory Max Operating T.Limit Temp")
            )
        check_temperature(
            alerter,
            f"card:{name}:memory",
            f"{name} card memory",
            memory,
            memory_limit,
        )


def check_hwmon_card(alerter, name, card):
    device = pci_sysfs_path(card["pciAddress"])
    sensors = sorted(device.glob("hwmon/hwmon*/temp1_input"))
    if not device.exists():
        alerter.raise_alert(
            f"card:{name}:read", f"{alerter.host}: {name} card is missing"
        )
        clear_card_readings(alerter, name)
        return

    current = read_millidegrees(sensors[0]) if sensors else None
    if current is None:
        alerter.raise_alert(
            f"card:{name}:read",
            f"{alerter.host}: {name} card's temperature can't be read",
        )
        return

    alerter.clear(f"card:{name}:read")
    limit = card["coreLimit"]
    if limit is None:
        for suffix in ("max", "crit"):
            limit = read_millidegrees(sensors[0].with_name(f"temp1_{suffix}"))
            if limit is not None:
                break
    check_temperature(
        alerter, f"card:{name}:core", f"{name} card", current, limit
    )


def check_cards(alerter, cards):
    active = {}
    for name, card in cards.items():
        if card["out"]:
            alerter.clear_prefix(f"card:{name}")
            alerter.clear_prefix(f"temperature:card:{name}")
            alerter.clear(f"fan:{name}")
        else:
            active[name] = card

    nvidia = {
        name: card for name, card in active.items() if card["driver"] == "nvidia"
    }
    if nvidia:
        check_nvidia_cards(alerter, nvidia)
    for name, card in active.items():
        if card["driver"] != "nvidia":
            check_hwmon_card(alerter, name, card)


def uno_rpm(channel):
    try:
        lines = Path("/run/gpu-fans-uno/status").read_text().splitlines()
    except OSError:
        return None
    for line in lines:
        fields = line.split()
        if "RPM" not in fields or "DUTY" not in fields:
            continue
        start = fields.index("RPM") + 1
        end = fields.index("DUTY")
        try:
            readings = [int(value) for value in fields[start:end]]
        except ValueError:
            return None
        if 0 <= channel < len(readings):
            return readings[channel]
    return None


def hwmon_rpm(channel, chip_name):
    matches = []
    for chip in sorted(Path("/sys/class/hwmon").glob("hwmon*")):
        try:
            name = (chip / "name").read_text().strip()
        except OSError:
            continue
        if chip_name is not None and name != chip_name:
            continue
        sensor = chip / f"fan{channel}_input"
        if sensor.exists():
            matches.append(sensor)
    if len(matches) != 1:
        return None
    try:
        return int(matches[0].read_text().strip())
    except (OSError, ValueError):
        return None


def check_fans(alerter, cards):
    for name, card in cards.items():
        fan = card["fan"]
        if card["out"] or fan is None:
            continue
        if f"card:{name}:read" in alerter.state["alerts"]:
            continue
        if fan["kind"] == "uno":
            rpm = uno_rpm(fan["channel"])
        else:
            rpm = hwmon_rpm(fan["channel"], fan["chip"])
        if rpm == 0:
            alerter.raise_alert(
                f"fan:{name}", f"{alerter.host}: {name} card fan reports 0 rpm"
            )
        elif rpm is not None:
            alerter.clear(f"fan:{name}")


def mounted(mount_point):
    return (
        run_command(["findmnt", "--noheadings", "--mountpoint", mount_point]).returncode
        == 0
    )


def check_pool(alerter, name, pool):
    mount_point = pool["mountPoint"]
    if pool["alertOnFill"]:
        statistics = os.statvfs(mount_point)
        if statistics.f_blocks:
            percent = (
                (statistics.f_blocks - statistics.f_bfree)
                * 100
                / statistics.f_blocks
            )
            check_fullness(alerter, f"pool:{name}", mount_point, percent)

    members = pool["members"]
    if not members:
        return
    pool_directory = Path("/sys/fs/bcachefs") / pool["uuid"]
    devices = sorted(pool_directory.glob("dev-*"))
    if not pool_directory.is_dir():
        raise RuntimeError(f"cannot read mounted bcachefs pool {pool['uuid']}")

    if len(devices) >= len(members):
        alerter.clear(f"degraded:{name}")
        return

    attached = {
        (device / "block").resolve().name
        for device in devices
        if (device / "block").exists()
    }
    missing = []
    for member_name, member in members.items():
        device = Path(member["device"])
        if not device.exists() or device.resolve().name not in attached:
            missing.append(member_name)
    detail = f"{len(devices)} of {len(members)} members attached"
    if missing:
        detail += f"; missing: {', '.join(sorted(missing))}"
    alerter.raise_alert(
        f"degraded:{name}",
        f"{alerter.host}: {mount_point} is mounted degraded ({detail})",
    )


def io_error_total(path):
    total = 0
    first_block = False
    header_seen = False
    for line in path.read_text().splitlines():
        if line.startswith("IO errors"):
            if header_seen:
                break
            header_seen = True
            first_block = True
        elif first_block and ":" in line:
            total += int(line.rsplit(":", 1)[1].strip())
    if not header_seen:
        raise ValueError(f"unrecognised bcachefs error counters in {path}")
    return total


def check_io_errors(alerter):
    observations = alerter.state["observations"].setdefault("ioErrors", {})
    for path in sorted(Path("/sys/fs/bcachefs").glob("*/dev-*/io_errors")):
        identity = f"{path.parent.parent.name}/{path.parent.name}"
        current = io_error_total(path)
        previous = observations.get(identity)
        key = f"bcachefs-io:{identity}"
        if previous is None:
            observations[identity] = current
        elif current < previous:
            observations[identity] = current
            alerter.clear(key)
        elif current > previous:
            delivered = alerter.event(
                key,
                f"{alerter.host}: bcachefs {identity} has {current - previous} new "
                f"I/O errors ({current} total)",
            )
            if delivered:
                observations[identity] = current


def check_storage(alerter, config):
    pools = config["pools"]
    mount_points = set(config["declaredMounts"])
    mount_points.update(pool["mountPoint"] for pool in pools.values())
    mounted_pools = {}
    for mount_point in sorted(mount_points):
        is_mounted = mounted(mount_point)
        mounted_pools[mount_point] = is_mounted
        key = f"mount:{mount_point}"
        if is_mounted:
            alerter.clear(key)
        else:
            alerter.raise_alert(
                key,
                f"{alerter.host}: declared file system {mount_point} is not mounted",
            )

    for name, pool in pools.items():
        if mounted_pools[pool["mountPoint"]]:
            check_pool(alerter, name, pool)
    check_io_errors(alerter)


def smartd_alert(alerter):
    failure = os.environ.get("SMARTD_FAILTYPE", "")
    if not failure or failure in {"EmailTest", "Temperature"}:
        return True
    device = os.environ.get("SMARTD_DEVICE", "unknown device")
    info = os.environ.get("SMARTD_DEVICEINFO", device)
    detail = (
        os.environ.get("SMARTD_FULLMESSAGE")
        or os.environ.get("SMARTD_MESSAGE")
        or failure
    ).strip()
    message = f"{alerter.host}: {info}: SMART {failure}\n{detail}"
    identity = "\0".join(
        [
            device,
            failure,
            detail,
            os.environ.get("SMARTD_TFIRSTEPOCH", ""),
        ]
    )
    key = "smartd:" + hashlib.sha256(identity.encode()).hexdigest()
    return alerter.raise_alert(key, message)


def firmware_alerts(alerter):
    result = run_command(
        ["fwupdmgr", "get-updates", "--json", "--no-metadata-check"]
    )
    if result.returncode == 2:
        return
    if result.returncode != 0:
        raise RuntimeError(
            result.stderr.strip()
            or f"fwupdmgr get-updates exited with status {result.returncode}"
        )
    report = json.loads(result.stdout)
    for device in report.get("Devices", []):
        device_id = device["DeviceId"]
        name = device.get("Name", device_id)
        for release in device.get("Releases", []):
            version = release.get("Version")
            if not version:
                continue
            alerter.raise_alert(
                f"firmware:{device_id}:{version}",
                f"{alerter.host}: firmware update for {name}: {version}",
            )


def hardware_alerts(alerter, config):
    recover_services(alerter)
    check_hwmon(alerter)
    check_cards(alerter, config["cards"])
    check_fans(alerter, config["cards"])
    check_storage(alerter, config)


def delivery_status(delivered):
    return 0 if delivered else 1


def build_parser():
    parser = argparse.ArgumentParser()
    parser.add_argument("--homeserver", required=True)
    parser.add_argument("--host-name", required=True)
    parser.add_argument("--room", required=True)
    parser.add_argument("--state-dir", required=True, type=Path)
    parser.add_argument("--token-file", required=True, type=Path)
    commands = parser.add_subparsers(dest="command", required=True)

    raise_parser = commands.add_parser("raise")
    raise_parser.add_argument("key")
    raise_parser.add_argument("message", nargs="+")

    clear_parser = commands.add_parser("clear")
    clear_parser.add_argument("key")

    temperature_parser = commands.add_parser("temperature")
    temperature_parser.add_argument("key")
    temperature_parser.add_argument("label")
    temperature_parser.add_argument("celsius", type=float)
    temperature_parser.add_argument("limit", type=float)

    fill_parser = commands.add_parser("fill")
    fill_parser.add_argument("key")
    fill_parser.add_argument("label")
    fill_parser.add_argument("percent", type=float)

    for name in ("unit-failed", "unit-succeeded"):
        unit_parser = commands.add_parser(name)
        unit_parser.add_argument("unit")

    hardware_parser = commands.add_parser("hardware")
    hardware_parser.add_argument("config", type=Path)

    for name in ("firmware", "smartd", "test"):
        commands.add_parser(name)
    return parser


def main():
    args = build_parser().parse_args()
    try:
        with Alerter(args) as alerter:
            if args.command == "raise":
                return delivery_status(
                    alerter.raise_alert(args.key, " ".join(args.message))
                )
            if args.command == "clear":
                alerter.clear(args.key)
                return 0
            if args.command == "temperature":
                check_temperature(
                    alerter,
                    f"external:{args.key}",
                    args.label,
                    args.celsius,
                    args.limit,
                )
                return 0
            if args.command == "fill":
                check_fullness(
                    alerter, f"external:{args.key}", args.label, args.percent
                )
                return 0
            if args.command == "unit-failed":
                return delivery_status(unit_failed(alerter, args.unit))
            if args.command == "unit-succeeded":
                alerter.clear(f"service:{args.unit}")
                return 0
            if args.command == "smartd":
                return delivery_status(smartd_alert(alerter))
            if args.command == "firmware":
                firmware_alerts(alerter)
                return 0
            if args.command == "hardware":
                hardware_alerts(alerter, json.loads(args.config.read_text()))
                return 0
            if args.command == "test":
                return delivery_status(
                    alerter.raise_alert(
                        f"test:{uuid.uuid4().hex}", f"{args.host_name}: test alert"
                    )
                )
    except (KeyError, OSError, RuntimeError, ValueError) as error:
        print(f"post-alert {args.command}: {error}", file=sys.stderr)
        return 1
    return 2


if __name__ == "__main__":
    sys.exit(main())
