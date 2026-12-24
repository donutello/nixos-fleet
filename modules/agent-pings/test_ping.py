"""python3 -m pytest test_ping.py (needs pytest)"""

import os
import socket

from ping import peer_uid


def test_a_caller_is_known_by_user_and_not_by_process():
    ours, theirs = socket.socketpair()
    with ours, theirs:
        assert os.getpid() != os.getuid()
        assert peer_uid(ours) == os.getuid()
