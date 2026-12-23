#!/usr/bin/env python3
"""Collect per-config bytes and enforce the monthly Hysteria2 allowance."""

import argparse
import json
import os
import subprocess
from datetime import datetime, timezone
from pathlib import Path

GIGABYTE = 1_000_000_000


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xray", required=True)
    parser.add_argument("--api-server", required=True)
    parser.add_argument("--state-directory", required=True, type=Path)
    parser.add_argument("--shape-map", required=True, type=Path)
    parser.add_argument("--tc", required=True)
    parser.add_argument("--upload-interface", required=True)
    parser.add_argument("--download-interface", required=True)
    return parser.parse_args()


def collect_counters(xray, api_server):
    result = subprocess.run(
        [xray, "api", "statsquery", f"--server={api_server}", "-reset"],
        check=True,
        capture_output=True,
        text=True,
    )
    response = json.loads(result.stdout)
    counters = []
    for stat in response.get("stat") or []:
        fields = stat["name"].split(">>>")
        if (
            len(fields) != 4
            or fields[0] != "user"
            or fields[2] != "traffic"
            or fields[3] not in {"uplink", "downlink"}
        ):
            continue
        value = int(stat.get("value", 0))  # Xray leaves a zero out.
        if value > 0:
            counters.append((fields[1], fields[3], value))
    return counters


def append_month(month_path, timestamp, counters):
    with month_path.open("a", encoding="utf-8") as output:
        for user, direction, value in counters:
            output.write(f"{timestamp}\t{user}\t{direction}\t{value}\n")


def read_shaped_users(shape_map):
    users = []
    with shape_map.open(encoding="utf-8") as source:
        for line in source:
            if not line.strip():
                continue
            number, name = line.rstrip("\n").split("\t", maxsplit=1)
            users.append((int(number), name))
    return users


def monthly_totals(month_path, shaped_users):
    totals = {name: 0 for _, name in shaped_users}
    with month_path.open(encoding="utf-8") as source:
        for line in source:
            if not line.strip():
                continue
            _timestamp, user, direction, value = line.rstrip("\n").split("\t")
            if direction not in {"uplink", "downlink"}:
                raise ValueError(f"Unknown usage direction: {direction}")
            base_user = user.removesuffix("-cdn")
            if base_user in totals:
                totals[base_user] += int(value)
    return totals


def read_top_ups(state_directory, month):
    try:
        return json.loads((state_directory / "top-ups" / f"{month}.json").read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}


def rate_for(total_bytes):
    if total_bytes < 128 * GIGABYTE:
        return "10gbit"
    if total_bytes < 144 * GIGABYTE:
        return "1100kbit"
    if total_bytes < 152 * GIGABYTE:
        return "550kbit"
    if total_bytes < 156 * GIGABYTE:
        return "275kbit"
    return "137kbit"


def apply_rate(tc, interfaces, number, rate):
    class_id = f"1:{4096 + number:x}"
    for interface in interfaces:
        subprocess.run(
            [
                tc,
                "class",
                "change",
                "dev",
                interface,
                "parent",
                "1:",
                "classid",
                class_id,
                "htb",
                "rate",
                rate,
                "ceil",
                rate,
                "burst",
                "64k",
                "cburst",
                "64k",
                "quantum",
                "65536",
            ],
            check=True,
        )


def main():
    args = parse_args()
    now = datetime.now(timezone.utc)
    timestamp = now.strftime("%Y-%m-%dT%H:%M")
    month_path = args.state_directory / f"{now:%Y-%m}.tsv"

    counters = collect_counters(args.xray, args.api_server)
    append_month(month_path, timestamp, counters)

    shaped_users = read_shaped_users(args.shape_map)
    totals = monthly_totals(month_path, shaped_users)
    top_ups = read_top_ups(args.state_directory, f"{now:%Y-%m}")
    allowance_lines = []
    interfaces = (args.upload_interface, args.download_interface)
    for number, name in shaped_users:
        total = totals[name]
        top_up = top_ups.get(name, 0)
        rate = rate_for(total - top_up)
        apply_rate(args.tc, interfaces, number, rate)
        allowance_lines.append(f"{name}\t{total}\t{rate}\t{top_up}\n")

    allowance_path = args.state_directory / "allowance.tsv"
    new_allowance_path = args.state_directory / "allowance.tsv.new"
    new_allowance_path.write_text("".join(allowance_lines), encoding="utf-8")
    os.replace(new_allowance_path, allowance_path)


if __name__ == "__main__":
    main()
