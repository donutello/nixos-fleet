"""unshare -rn python3 test_hotplug_relay.py (needs user namespaces)"""

import os
import socket
import subprocess
import sys
from pathlib import Path

relay = Path(__file__).with_name("hotplug-relay.py")
inside = subprocess.Popen(
    ["unshare", "-n", sys.executable, "-c", """
import socket, sys
listener = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 15)
listener.bind((0, 2))
listener.settimeout(10)
print("listening", flush=True)
print(listener.recv(4096).decode(), flush=True)
"""],
    stdout=subprocess.PIPE,
    text=True,
)
assert inside.stdout.readline() == "listening\n"
running = subprocess.Popen([sys.executable, relay, str(inside.pid)], stdout=subprocess.PIPE, text=True)
try:
    assert running.stdout.readline() == "relaying\n"
    sender = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, 15)
    try:
        sender.sendto(b"a new mouse", (0, 2))
    except ConnectionRefusedError:
        pass
    assert inside.communicate(timeout=15)[0] == "a new mouse\n"
finally:
    running.kill()
    inside.kill()
print("ok")
