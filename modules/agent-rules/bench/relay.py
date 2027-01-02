#!/usr/bin/env python3
"""The one address a sandboxed run reaches: a Unix socket outside the sandbox, a loopback port inside it.

Inside, `relay.py PORT SOCKET COMMAND...` runs the command with the port open. Bytes pass as they are, TLS included.
"""

import select
import socket
import subprocess
import sys
import threading


def carry(client, connect):
    try:
        with client, connect() as server:
            other = {client: server, server: client}
            while True:
                for source in select.select(list(other), [], [])[0]:
                    data = source.recv(65536)
                    if not data:
                        return
                    other[source].sendall(data)
    except OSError:
        return


def serve(listener, connect):
    """Join every connection the listener takes to a new one of `connect`, on threads of their own."""

    def accept():
        while True:
            try:
                client = listener.accept()[0]
            except OSError:
                return
            threading.Thread(target=carry, args=(client, connect), daemon=True).start()

    threading.Thread(target=accept, daemon=True).start()


def unix(path):
    connection = socket.socket(socket.AF_UNIX)
    connection.connect(path)
    return connection


def main():
    port, path, *command = sys.argv[1:]
    listener = socket.create_server(("127.0.0.1", int(port)))
    serve(listener, lambda: unix(path))
    raise SystemExit(subprocess.run(command).returncode)


if __name__ == "__main__":
    main()
