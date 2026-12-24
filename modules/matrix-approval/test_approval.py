"""python3 -m pytest test_approval.py (needs pytest)"""

import os
import socket
from types import SimpleNamespace

import pytest
from approval import ApprovalService, peer_uid

PERSON = "@person:example.org"


def answer(body, sender=PERSON, to="$first"):
    """The states of two open requests after one message in their room."""
    requests = {
        name: {
            "approver": PERSON,
            "channel": "person",
            "proposal_event": f"${name}",
            "status": "pending",
        }
        for name in ("first", "second")
    }
    ran = []
    service = SimpleNamespace(
        execute=lambda record: record["proposal_event"],
        spawn=ran.append,
        store=SimpleNamespace(data={"requests": requests}, save=lambda: None),
    )
    content = {"body": body, "msgtype": "m.text"}
    if to is not None:
        content["m.relates_to"] = {"m.in_reply_to": {"event_id": to}}
    ApprovalService.consider(
        service,
        "person",
        {
            "content": content,
            "event_id": "$answer",
            "sender": sender,
            "type": "m.room.message",
        },
    )
    return requests["first"]["status"], requests["second"]["status"], ran


def test_a_caller_is_known_by_user_and_not_by_process():
    ours, theirs = socket.socketpair()
    with ours, theirs:
        assert os.getpid() != os.getuid()
        assert peer_uid(ours) == os.getuid()


@pytest.mark.parametrize(
    "body", ["approved", "Approved", "approve", "Yes.", "> <@bot> run it\n\nApproved "]
)
def test_one_word_approves_only_the_message_it_answers(body):
    assert answer(body) == ("approved", "pending", ["$first"])


@pytest.mark.parametrize("body", ["rejected", "Reject", "No"])
def test_one_word_rejects(body):
    assert answer(body) == ("rejected", "pending", [])


@pytest.mark.parametrize(
    "message",
    [
        {"body": "not approved"},
        {"body": "approved?"},
        {"body": "> approved"},
        {"body": "approved", "to": None},
        {"body": "approved", "to": "$other"},
        {"body": "approved", "sender": "@bot:example.org"},
    ],
)
def test_anything_else_decides_nothing(message):
    assert answer(**message) == ("pending", "pending", [])
