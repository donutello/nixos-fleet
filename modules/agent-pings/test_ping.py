"""python3 -m pytest test_ping.py (needs pytest)"""

import os
import socket

from ping import SocketListener, peer_uid, socket_call


def test_a_caller_is_known_by_user_and_not_by_process():
    ours, theirs = socket.socketpair()
    with ours, theirs:
        assert os.getpid() != os.getuid()
        assert peer_uid(ours) == os.getuid()


def test_a_caller_receives_the_reply(tmp_path):
    path = str(tmp_path / "s.sock")
    listener = SocketListener(path, os.getuid(), lambda uid, payload: {"status": "sent"})
    listener.start()
    try:
        assert socket_call(path, {"action": "post"}, timeout=5) == {"status": "sent"}
    finally:
        listener.close()
