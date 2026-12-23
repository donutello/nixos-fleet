#!/usr/bin/env python3
"""Collect VPN usage, administer top-ups and print monthly allowance reports."""

import argparse
import fcntl
import json
import os
import subprocess
import sys
import time
import urllib.request
from collections import defaultdict
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation
from pathlib import Path

GIGABYTE = 1_000_000_000
POLL_SECONDS = 5
WRITE_SECONDS = 300
ABROAD_ROUTES = {"cdn-out", "hysteria-out", "hysteria-stable", "shape"}
WIREGUARD_STEPS = [
    (32 * GIGABYTE, "100gbit"),
    (48 * GIGABYTE, "1100kbit"),
    (56 * GIGABYTE, "550kbit"),
    (60 * GIGABYTE, "275kbit"),
]
HYSTERIA_STEPS = [
    (128 * GIGABYTE, "10gbit"),
    (144 * GIGABYTE, "1100kbit"),
    (152 * GIGABYTE, "550kbit"),
    (156 * GIGABYTE, "275kbit"),
]
LAST_RATE = "137kbit"
FULL_RATES = {"10gbit", "100gbit"}
RATE_LABELS = {
    "10gbit": "full speed",
    "100gbit": "full speed",
    "1100kbit": "1.1 Mbit/s",
    "550kbit": "550 kbit/s",
    "275kbit": "275 kbit/s",
    "137kbit": "137 kbit/s",
}


def current_month():
    return datetime.now(timezone.utc).strftime("%Y-%m")


def rate_for(total, steps, top_up=0):
    return next(
        (rate for limit, rate in steps if total < limit + top_up),
        LAST_RATE,
    )


def read_shape_map(path):
    shaped = []
    with path.open(encoding="utf-8") as source:
        for line in source:
            if line.strip():
                number, name = line.rstrip("\n").split("\t", maxsplit=1)
                shaped.append((name, int(number)))
    return shaped


def top_up_path(state_directory, month):
    return state_directory / "top-ups" / f"{month}.json"


def read_top_ups(state_directory, month):
    try:
        source = top_up_path(state_directory, month).open(encoding="utf-8")
    except FileNotFoundError:
        return {}
    with source:
        values = json.load(source)
    if not isinstance(values, dict):
        raise ValueError("a monthly top-up file must contain a JSON object")
    for name, value in values.items():
        if not isinstance(name, str) or not isinstance(value, int) or value < 0:
            raise ValueError("monthly top-ups must map config names to byte counts")
    return values


def read_local_month(path):
    usage = defaultdict(lambda: defaultdict(int))
    try:
        source = path.open(encoding="utf-8")
    except FileNotFoundError:
        return usage
    with source:
        for line in source:
            if not line.strip():
                continue
            _timestamp, name, route, upload, download = line.rstrip("\n").split("\t")
            usage[name][route] += int(upload) + int(download)
    return usage


def write_pending(state_directory, month, pending):
    if not pending:
        return
    timestamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M")
    path = state_directory / f"{month}.tsv"
    with path.open("a", encoding="utf-8") as output:
        for (name, route), (upload, download) in sorted(pending.items()):
            output.write(f"{timestamp}\t{name}\t{route}\t{upload}\t{download}\n")


def apply_rate(tc, number, rate):
    for base in (0x1000, 0x2000):
        subprocess.run(
            [
                tc,
                "class",
                "change",
                "dev",
                "lo",
                "parent",
                "1:",
                "classid",
                f"1:{base + number:x}",
                "htb",
                "rate",
                rate,
                "ceil",
                rate,
                "burst",
                "256k",
                "cburst",
                "256k",
                "quantum",
                "65536",
            ],
            check=True,
        )


def month_abroad(state_directory, month):
    totals = defaultdict(int)
    for name, routes in read_local_month(
        state_directory / f"{month}.tsv"
    ).items():
        totals[name] = sum(
            total for route, total in routes.items() if route in ABROAD_ROUTES
        )
    return totals


def collect(args):
    args.state_directory.mkdir(parents=True, exist_ok=True)
    with args.peer_map.open(encoding="utf-8") as source:
        peer_addresses = json.load(source)
    shaped = read_shape_map(args.shape_map)

    month = current_month()
    abroad = month_abroad(args.state_directory, month)
    seen = None
    pending = defaultdict(lambda: [0, 0])
    last_total = None
    applied = {}
    last_shape = 0.0
    last_full_shape = 0.0
    last_write = time.monotonic()

    while True:
        now = time.time()
        observed_month = current_month()
        if observed_month != month:
            write_pending(args.state_directory, month, pending)
            pending.clear()
            month = observed_month
            abroad.clear()
            applied.clear()
            last_write = time.monotonic()

        try:
            with urllib.request.urlopen(args.api, timeout=5) as response:
                data = json.load(response)
        except OSError:
            time.sleep(POLL_SECONDS)
            continue

        # What connections carried before this start is already in the month's file.
        if seen is None:
            seen = {
                connection["id"]: (None, connection["upload"], connection["download"])
                for connection in data.get("connections") or []
            }

        current = {}
        claimed = [0, 0]
        for connection in data.get("connections") or []:
            source_ip = connection["metadata"]["sourceIP"]
            name = peer_addresses.get(source_ip, source_ip)
            chains = connection.get("chains") or [""]
            chain = chains[0]
            route = "shape" if chain.startswith("shape-") else chain
            key = (name, route)
            previous = seen.get(connection["id"])
            old_upload, old_download = previous[1:] if previous else (0, 0)
            upload_delta = connection["upload"] - old_upload
            download_delta = connection["download"] - old_download
            claimed[0] += upload_delta
            claimed[1] += download_delta
            current[connection["id"]] = (
                key,
                connection["upload"],
                connection["download"],
            )

            # The marked hop's second leg repeats the peer connection's counters.
            if source_ip in {"127.0.0.1", "::1"}:
                continue
            pending[key][0] += upload_delta
            pending[key][1] += download_delta
            if route in ABROAD_ROUTES:
                abroad[name] += upload_delta + download_delta

        total = (data["uploadTotal"], data["downloadTotal"])
        if (
            last_total is not None
            and total[0] >= last_total[0]
            and total[1] >= last_total[1]
        ):
            pending[("?", "-")][0] += (
                total[0] - last_total[0] - claimed[0]
            )
            pending[("?", "-")][1] += (
                total[1] - last_total[1] - claimed[1]
            )
        seen = current
        last_total = total

        # Rates are derived from persisted monthly usage and top-ups, so restarts need no shaping state.
        if now - last_shape >= 60:
            full_shape = now - last_full_shape >= 600
            top_ups = read_top_ups(args.state_directory, month)
            for name, number in shaped:
                rate = rate_for(
                    abroad[name],
                    WIREGUARD_STEPS,
                    top_ups.get(name, 0),
                )
                if full_shape or applied.get(name) != rate:
                    apply_rate(args.tc, number, rate)
                    applied[name] = rate
            last_shape = now
            if full_shape:
                last_full_shape = now

        if time.monotonic() - last_write >= WRITE_SECONDS:
            write_pending(args.state_directory, month, pending)
            pending.clear()
            last_write = time.monotonic()

        time.sleep(POLL_SECONDS)


def upstream_ssh(args, command):
    result = subprocess.run(
        [
            args.ssh,
            "-i",
            args.identity,
            "-o",
            "BatchMode=yes",
            "-o",
            "IdentitiesOnly=yes",
            "-o",
            f"UserKnownHostsFile={args.known_hosts}",
            "-o",
            "StrictHostKeyChecking=yes",
            args.upstream,
            command,
        ],
        capture_output=True,
        check=False,
        text=True,
    )
    if result.returncode != 0:
        raise RuntimeError(
            result.stderr.strip() or "the upstream usage read failed"
        )
    return result.stdout


def upstream_month(args, month):
    usage = defaultdict(lambda: [0, 0])
    for line in upstream_ssh(args, month).splitlines():
        if not line.strip():
            continue
        _timestamp, user, direction, value = line.split("\t")
        if direction not in {"uplink", "downlink"}:
            raise ValueError(f"unknown upstream usage direction: {direction}")
        is_cdn = user.endswith("-cdn")
        name = user.removesuffix("-cdn")
        usage[name][int(is_cdn)] += int(value)
    return usage


def upstream_allowance(args):
    allowance = {}
    for line in upstream_ssh(args, "allowance").splitlines():
        if not line.strip():
            continue
        fields = line.split("\t")
        if len(fields) not in {3, 4}:
            raise ValueError("upstream allowance rows must have three or four fields")
        name, total, rate = fields[:3]
        top_up = int(fields[3]) if len(fields) == 4 else None
        if rate not in RATE_LABELS:
            raise ValueError(f"unknown upstream allowance rate: {rate}")
        allowance[name] = {
            "rate": rate,
            "top_up": top_up,
            "total": int(total),
        }
    return allowance


def post_slowdown(args, month, kind, name, rate):
    key = f"vpn-allowance:{month}:{kind.lower()}:{name}"
    message = (
        f"{args.host_name}: VPN {kind} config {name} "
        f"slowed to {RATE_LABELS[rate]}"
    )
    result = subprocess.run(
        [args.post_alert, "raise", key, message],
        check=False,
    )
    return result.returncode == 0


def alert_allowances(args):
    month = current_month()
    top_ups = read_top_ups(args.state_directory, month)
    with args.wireguard_exemptions.open(encoding="utf-8") as source:
        wireguard_exemptions = set(json.load(source))
    with args.hysteria_exemptions.open(encoding="utf-8") as source:
        hysteria_exemptions = set(json.load(source))

    delivered = True
    abroad = month_abroad(args.state_directory, month)
    for name, total in sorted(abroad.items()):
        if name in wireguard_exemptions:
            continue
        rate = rate_for(total, WIREGUARD_STEPS, top_ups.get(name, 0))
        if rate in FULL_RATES:
            continue
        if not post_slowdown(args, month, "WireGuard", name, rate):
            delivered = False

    for name, record in sorted(upstream_allowance(args).items()):
        rate = record["rate"]
        if name in hysteria_exemptions or rate in FULL_RATES:
            continue
        if not post_slowdown(args, month, "Hysteria2", name, rate):
            delivered = False
    return 0 if delivered else 1


def format_top_up(value):
    return "-" if value is None else f"{value / GIGABYTE:.2f}"


def print_wireguard(local_usage, exemptions, top_ups):
    rows = []
    unclaimed = 0
    for name, routes in local_usage.items():
        if name == "?":
            unclaimed = sum(routes.values())
            continue
        foreign = sum(
            total for route, total in routes.items() if route in ABROAD_ROUTES
        )
        direct = routes.get("direct-out", 0)
        top_up = top_ups.get(name, 0)
        step = (
            "exempt"
            if name in exemptions
            else RATE_LABELS[rate_for(foreign, WIREGUARD_STEPS, top_up)]
        )
        rows.append((name, foreign, direct, top_up, step))

    print("WireGuard configs (only traffic abroad consumes the 32 GB allowance):")
    print(
        f"{'Config':24} {'Abroad GB':>12} {'Russian direct GB':>18} "
        f"{'Top-up GB':>10}  Step"
    )
    for name, foreign, direct, top_up, step in sorted(
        rows, key=lambda row: (-row[1], row[0])
    ):
        print(
            f"{name:24} {foreign / GIGABYTE:12.2f} "
            f"{direct / GIGABYTE:18.2f} {top_up / GIGABYTE:10.2f}  {step}"
        )
    if unclaimed:
        print(
            f"\nUnclaimed between polls: {unclaimed / GIGABYTE:.2f} GB "
            "(the connection-log residue; not charged to a config)"
        )


def print_hysteria(upstream_usage, allowance, exemptions, is_current_month):
    print("\nHysteria2 configs (all traffic, including the CDN route, is abroad):")
    print(
        f"{'Config':24} {'Hysteria2 GB':>13} {'CDN GB':>10} "
        f"{'Total GB':>10} {'Top-up GB':>10}  Step"
    )
    rows = []
    for name, (hysteria, cdn) in upstream_usage.items():
        total = hysteria + cdn
        record = allowance.get(name) if is_current_month else None
        if record is not None:
            top_up = record["top_up"]
        else:
            top_up = 0 if name in exemptions else None

        if name in exemptions:
            step = "exempt"
        elif record is not None:
            step = RATE_LABELS[record["rate"]]
        elif top_up is not None:
            step = RATE_LABELS[
                rate_for(total, HYSTERIA_STEPS, top_up)
            ]
        else:
            step = "unknown"
        rows.append((name, hysteria, cdn, total, top_up, step))

    for name, hysteria, cdn, total, top_up, step in sorted(
        rows, key=lambda row: (-row[3], row[0])
    ):
        print(
            f"{name:24} {hysteria / GIGABYTE:13.2f} "
            f"{cdn / GIGABYTE:10.2f} {total / GIGABYTE:10.2f} "
            f"{format_top_up(top_up):>10}  {step}"
        )
    if any(row[4] is None for row in rows):
        print(
            "\nA dash or unknown step means the exit supplied no top-up history; "
            "it does not mean zero."
        )
    cdn_total = sum(cdn for _hysteria, cdn in upstream_usage.values())
    print(f"\nCDN route total: {cdn_total / GIGABYTE:.2f} GB")


def add_top_ups(args):
    with args.config_names.open(encoding="utf-8") as source:
        known_names = json.load(source)
    if not isinstance(known_names, list) or not all(
        isinstance(name, str) for name in known_names
    ):
        raise ValueError("the config-name register must be a JSON string array")

    if "all" in args.configs:
        if args.configs != ["all"]:
            raise ValueError("all must be the only config argument")
        names = known_names
    else:
        names = list(dict.fromkeys(args.configs))
        unknown = sorted(set(names) - set(known_names))
        if unknown:
            raise ValueError(f"unknown or never slowed config: {', '.join(unknown)}")

    try:
        amount = Decimal(args.gigabytes)
    except InvalidOperation as error:
        raise ValueError("GB must be a positive decimal number") from error
    byte_amount = amount * GIGABYTE
    if not amount.is_finite() or amount <= 0 or byte_amount != int(byte_amount):
        raise ValueError("GB must be a positive decimal number of whole bytes")
    byte_amount = int(byte_amount)

    month = current_month()
    directory = args.state_directory / "top-ups"
    directory.mkdir(parents=True, exist_ok=True)
    lock_path = directory / f"{month}.lock"
    with lock_path.open("a+", encoding="utf-8") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        top_ups = read_top_ups(args.state_directory, month)
        for name in names:
            top_ups[name] = top_ups.get(name, 0) + byte_amount

        path = top_up_path(args.state_directory, month)
        temporary = directory / f"{month}.json.tmp"
        with temporary.open("w", encoding="utf-8") as output:
            json.dump(top_ups, output, indent=2, sort_keys=True)
            output.write("\n")
            output.flush()
            os.fsync(output.fileno())
        temporary.chmod(0o644)
        os.replace(temporary, path)
        fcntl.flock(lock.fileno(), fcntl.LOCK_UN)

    print(
        f"Added {amount} GB to {len(names)} config(s) for {month}; "
        "the next collection applies the new steps."
    )


def report(args):
    month = args.month or current_month()
    try:
        parsed = datetime.strptime(month, "%Y-%m")
    except ValueError as error:
        raise ValueError("the month must be YYYY-MM") from error
    if parsed.strftime("%Y-%m") != month:
        raise ValueError("the month must be YYYY-MM")

    local_usage = read_local_month(args.state_directory / f"{month}.tsv")
    top_ups = read_top_ups(args.state_directory, month)
    with args.wireguard_exemptions.open(encoding="utf-8") as source:
        exemptions = set(json.load(source))
    with args.hysteria_exemptions.open(encoding="utf-8") as source:
        hysteria_exemptions = set(json.load(source))
    upstream_usage = upstream_month(args, month)
    is_current_month = month == current_month()
    allowance = upstream_allowance(args) if is_current_month else {}

    print(f"{month}\n")
    print_wireguard(local_usage, exemptions, top_ups)
    print_hysteria(
        upstream_usage,
        allowance,
        hysteria_exemptions,
        is_current_month,
    )


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)

    collector = commands.add_parser("collect")
    collector.add_argument("--api", required=True)
    collector.add_argument("--state-directory", required=True, type=Path)
    collector.add_argument("--peer-map", required=True, type=Path)
    collector.add_argument("--shape-map", required=True, type=Path)
    collector.add_argument("--tc", required=True)

    alerter = commands.add_parser("alert")
    alerter.add_argument("--state-directory", required=True, type=Path)
    alerter.add_argument("--ssh", required=True)
    alerter.add_argument("--identity", required=True)
    alerter.add_argument("--known-hosts", required=True)
    alerter.add_argument("--upstream", required=True)
    alerter.add_argument("--wireguard-exemptions", required=True, type=Path)
    alerter.add_argument("--hysteria-exemptions", required=True, type=Path)
    alerter.add_argument("--host-name", required=True)
    alerter.add_argument("--post-alert", required=True)

    reporter = commands.add_parser("report")
    reporter.add_argument("month", nargs="?")
    reporter.add_argument("--state-directory", required=True, type=Path)
    reporter.add_argument("--ssh", required=True)
    reporter.add_argument("--identity", required=True)
    reporter.add_argument("--known-hosts", required=True)
    reporter.add_argument("--upstream", required=True)
    reporter.add_argument("--wireguard-exemptions", required=True, type=Path)
    reporter.add_argument("--hysteria-exemptions", required=True, type=Path)

    allowance = commands.add_parser("allowance")
    allowance.add_argument("--state-directory", required=True, type=Path)
    allowance.add_argument("--config-names", required=True, type=Path)
    allowance_commands = allowance.add_subparsers(
        dest="allowance_command",
        required=True,
    )
    add = allowance_commands.add_parser("add")
    add.add_argument("configs", nargs="+", metavar="CONFIG")
    add.add_argument("gigabytes", metavar="GB")
    return parser.parse_args()


def main():
    args = parse_args()
    try:
        if args.command == "collect":
            collect(args)
        elif args.command == "alert":
            return alert_allowances(args)
        elif args.command == "report":
            report(args)
        else:
            add_top_ups(args)
    except (
        KeyError,
        OSError,
        RuntimeError,
        ValueError,
        subprocess.CalledProcessError,
    ) as error:
        print(f"vpn-usage: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
