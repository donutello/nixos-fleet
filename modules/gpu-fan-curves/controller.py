import argparse
import csv
import glob
import json
import os
import re
import select
import subprocess
import sys
import termios
import time
from pathlib import Path

POLL_SECONDS = 5
SERIAL_REPLY_SECONDS = 2
UNO_BOOT_SECONDS = 2
MAX_REPORTED_LIMIT_C = 120
NUMBER = re.compile(r"-?\d+(?:\.\d+)?")

# tuned: both compute cards' curves leave a 45 °C cool band and reach full duty 10 °C below a limit.
CURVE_LOW_BELOW_LIMIT_C = 45
CURVE_FULL_BELOW_LIMIT_C = 10

# tuned: each A100's fan starts from a standstill at 8% and stops below that duty.
A100_START_DUTY = 8
A100_FULL_DUTY = 100

# tuned: the CMP 90HX fan starts at 14/255; 90/255 is the quiet ceiling and 37% is already too loud.
BOARD_START_DUTY = 14
BOARD_QUIET_DUTY = 90
BOARD_FULL_DUTY = 255


def run_command(arguments):
    return subprocess.run(
        arguments,
        capture_output=True,
        check=False,
        errors="replace",
        text=True,
    )


def pci_address(value):
    match = re.fullmatch(
        r"(?:([0-9a-fA-F]+):)?([0-9a-fA-F]+):([0-9a-fA-F]+)\.([0-9a-fA-F])",
        value.strip(),
    )
    if match is None:
        raise ValueError(f"invalid PCI address: {value}")
    domain, bus, device, function = match.groups()
    return (
        f"{int(domain or '0', 16):04x}:{int(bus, 16):02x}:"
        f"{int(device, 16):02x}.{int(function, 16)}"
    )


def temperature(value):
    if value is None:
        return None
    match = NUMBER.search(str(value))
    return float(match.group()) if match else None


def read_gpu_limits():
    result = run_command(["nvidia-smi", "-q", "-d", "TEMPERATURE"])
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or "nvidia-smi limits query failed")

    limits = {}
    current = None
    for line in result.stdout.splitlines():
        header = re.match(r"^GPU\s+([0-9A-Fa-f:.]+)\s*$", line)
        if header:
            current = pci_address(header.group(1))
            limits[current] = {}
        elif current is not None and ":" in line:
            key, value = line.split(":", 1)
            limits[current][key.strip()] = value.strip()
    return limits


def read_temperatures():
    indexes = run_command(
        [
            "nvidia-smi",
            "--query-gpu=index,pci.bus_id",
            "--format=csv,noheader,nounits",
        ]
    )
    if indexes.returncode != 0:
        raise RuntimeError(indexes.stderr.strip() or "nvidia-smi card query failed")

    index_by_address = {}
    for fields in csv.reader(indexes.stdout.splitlines(), skipinitialspace=True):
        if len(fields) != 2:
            continue
        index, bus = (field.strip() for field in fields)
        index_by_address[pci_address(bus)] = int(index)

    readings = run_command(["gpu-temps"])
    if readings.returncode != 0:
        raise RuntimeError(readings.stderr.strip() or "gpu-temps failed")

    temperatures = {}
    for line in readings.stdout.splitlines():
        fields = line.split()
        if len(fields) < 3 or not fields[0].isdigit():
            continue
        temperatures[int(fields[0])] = (
            temperature(fields[1]),
            temperature(fields[2]),
        )
    return index_by_address, temperatures


def valid_limit(value):
    return value is not None and 0 < value <= MAX_REPORTED_LIMIT_C


def sensor_duty(reading, limit, start, full, quiet=None):
    if not valid_limit(limit):
        return full
    if reading <= limit - CURVE_LOW_BELOW_LIMIT_C:
        return start
    if reading >= limit - CURVE_FULL_BELOW_LIMIT_C:
        return full

    low = limit - CURVE_LOW_BELOW_LIMIT_C
    high = limit - CURVE_FULL_BELOW_LIMIT_C
    if quiet is None:
        duty = start + (reading - low) * (full - start) / (high - low)
        return round(duty)

    # Quiet for the first three quarters of the range, where everyday work stays; the last quarter climbs to full.
    knee = low + (high - low) * 3 / 4
    if reading <= knee:
        duty = start + (reading - low) * (quiet - start) / (knee - low)
    else:
        duty = quiet + (reading - knee) * (full - quiet) / (high - knee)
    return round(duty)


def card_duty(card, core, memory, reported_limits, mode):
    if mode == "board":
        start = BOARD_START_DUTY
        full = BOARD_FULL_DUTY
        quiet = BOARD_QUIET_DUTY
    else:
        start = A100_START_DUTY
        full = A100_FULL_DUTY
        quiet = None

    core_limit = card["coreLimit"]
    if core_limit is None:
        core_limit = temperature(reported_limits.get("GPU Max Operating Temp"))
    memory_limit = card["memoryLimit"]
    if memory_limit is None:
        memory_limit = temperature(
            reported_limits.get("Memory Max Operating Temp")
            or reported_limits.get("Memory Max Operating T.Limit Temp")
        )

    # An unreadable core or an unusable limit requests full cooling; an absent memory reading leaves the core in control.
    core_duty = (
        full
        if core is None
        else sensor_duty(core, core_limit, start, full, quiet)
    )
    memory_duty = (
        0
        if memory is None
        else sensor_duty(memory, memory_limit, start, full, quiet)
    )
    return max(core_duty, memory_duty)


def evaluate(cards, mode, limits):
    index_by_address, readings = read_temperatures()
    duties = []
    descriptions = []
    for card in cards:
        if card["out"]:
            duties.append(None)
            descriptions.append(f"{card['name']}: out; fixed Uno duty")
            continue

        address = pci_address(card["pciAddress"])
        index = index_by_address.get(address)
        core, memory = readings.get(index, (None, None))
        duty = card_duty(
            card,
            core,
            memory,
            limits.get(address, {}),
            mode,
        )
        duties.append(duty)
        core_text = "?" if core is None else f"{core:g}"
        memory_text = "?" if memory is None else f"{memory:g}"
        unit = "/255" if mode == "board" else "%"
        descriptions.append(
            f"{card['name']}: core {core_text} °C, memory {memory_text} °C, "
            f"duty {duty}{unit}"
        )
    return duties, descriptions


def failed_duties(cards, mode, error):
    full = BOARD_FULL_DUTY if mode == "board" else A100_FULL_DUTY
    duties = [None if card["out"] else full for card in cards]
    detail = str(error).replace("\n", " ") or error.__class__.__name__
    return duties, [f"card readings unavailable; requesting full duty: {detail}"]


def prepare_board(status_path):
    chips = glob.glob("/sys/devices/platform/nct6775.*/hwmon/hwmon*")
    if len(chips) != 1:
        raise RuntimeError(f"expected one nct6775 hwmon directory, found {len(chips)}")
    chip = Path(chips[0])
    for setting in ("pwm1_mode", "pwm1_enable"):
        saved = status_path.parent / setting
        if not saved.exists():
            saved.write_text((chip / setting).read_text())
        (chip / setting).write_text("1\n")
    return chip / "pwm1"


def write_status(path, lines):
    temporary = path.with_suffix(".tmp")
    temporary.write_text("\n".join(lines) + "\n")
    os.replace(temporary, path)


def open_uno(device):
    fd = os.open(device, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attributes = termios.tcgetattr(fd)
    attributes[0] = 0
    attributes[1] = 0
    attributes[2] = (
        termios.CS8 | termios.CREAD | termios.CLOCAL
    )
    attributes[3] = 0
    attributes[4] = termios.B115200
    attributes[5] = termios.B115200
    attributes[6][termios.VMIN] = 0
    attributes[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attributes)
    termios.tcflush(fd, termios.TCIOFLUSH)
    os.set_blocking(fd, True)

    # Opening the serial port resets the Uno, whose bootloader pauses before starting the fan firmware.
    time.sleep(UNO_BOOT_SECONDS)
    return fd


def serial_exchange(fd, command):
    payload = command.encode() + b"\n"
    while payload:
        written = os.write(fd, payload)
        payload = payload[written:]

    deadline = time.monotonic() + SERIAL_REPLY_SECONDS
    reply = bytearray()
    while not reply.endswith(b"\n"):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("the Uno did not reply")
        readable, _, _ = select.select([fd], [], [], remaining)
        if not readable:
            raise TimeoutError("the Uno did not reply")
        chunk = os.read(fd, 1)
        if not chunk:
            continue
        reply.extend(chunk)
        if len(reply) > 128:
            raise RuntimeError("the Uno returned an overlong reply")
    return reply.decode(errors="replace").strip()


def build_parser():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["board", "uno"])
    parser.add_argument("config", type=Path)
    parser.add_argument("--device", default="/dev/gpu-fans")
    parser.add_argument("--status", required=True, type=Path)
    return parser


def main():
    args = build_parser().parse_args()
    cards = json.loads(args.config.read_text())["cards"]
    pwm = prepare_board(args.status) if args.mode == "board" else None
    serial = open_uno(args.device) if args.mode == "uno" else None
    limits = {}

    while True:
        try:
            if not limits:
                limits = read_gpu_limits()
            duties, descriptions = evaluate(cards, args.mode, limits)
        except (OSError, RuntimeError, ValueError) as error:
            limits = {}
            duties, descriptions = failed_duties(cards, args.mode, error)

        if args.mode == "board":
            active_duties = [duty for duty in duties if duty is not None]
            pwm.write_text(f"{max(active_duties)}\n")
        else:
            values = ["-" if duty is None else str(duty) for duty in duties]
            reply = serial_exchange(serial, f"S {' '.join(values)}")
            descriptions.append(reply)
        write_status(args.status, descriptions)
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, TimeoutError, ValueError) as error:
        print(f"gpu-fans-controller: {error}", file=sys.stderr)
        sys.exit(1)
