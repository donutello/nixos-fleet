"""Repeats the host's udev messages in a container's network namespace: `hotplug-relay.py PID_IN_CONTAINER`.

udev tells programs about a new device over a netlink socket, which reaches only its own network namespace, and no udevd
runs in the container. Without this, what is plugged in after the desktop started doesn't exist for it.
"""

import contextlib
import os
import socket
import sys

NETLINK_KOBJECT_UEVENT = 15
UDEV_GROUP = 2  # what udevd has processed; group 1 is the kernel's own, raw messages


def uevent_socket():
    return socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, NETLINK_KOBJECT_UEVENT)


def main(pid):
    host = uevent_socket()
    host.bind((0, UDEV_GROUP))
    # A socket stays in the namespace it was made in.
    with open(f"/proc/{pid}/ns/net") as namespace:
        os.setns(namespace.fileno(), os.CLONE_NEWNET)
    container = uevent_socket()
    print("relaying", flush=True)
    while True:
        message = host.recv(1 << 16)
        # Nobody listening is no fault.
        with contextlib.suppress(ConnectionRefusedError):
            container.sendto(message, (0, UDEV_GROUP))


if __name__ == "__main__":
    main(int(sys.argv[1]))
