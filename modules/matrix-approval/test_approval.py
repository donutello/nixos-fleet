"""python3 -m pytest test_approval.py (needs pytest)"""

import asyncio
import os
import socket
from types import SimpleNamespace

import pytest
from approval import ApprovalService, MatrixChannel, MatrixError, peer_uid

PERSON = "@person:example.org"


def decide(event):
    """The states of two open requests after one event in their room."""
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
    ApprovalService.consider(service, "person", {"event_id": "$answer", **event})
    return requests["first"]["status"], requests["second"]["status"], ran


def react(key, sender=PERSON, to="$first", rel_type="m.annotation"):
    relation = {"event_id": to, "key": key, "rel_type": rel_type}
    return decide(
        {
            "content": {"m.relates_to": relation},
            "sender": sender,
            "type": "m.reaction",
        }
    )


class Room:
    """Stands in for Matrix: keeps what the bot sends, and can refuse its reactions."""

    def __init__(self, refuse=None):
        self.refuse = refuse
        self.sent = {}

    async def send(self, room_id, transaction, content, kind="m.room.message"):
        if self.refuse and kind == "m.reaction":
            raise MatrixError("refused", self.refuse)
        self.sent[transaction] = kind, content
        return {"event_id": f"${transaction}"}


def channel_with(room):
    record = {
        "arguments": ["systemctl restart x"],
        "box": None,
        "channel": "person",
        "created": 1,
        "description": "Run a line",
        "host": "server",
        "proposal_event": None,
        "request": "0a1b2c3d",
        "requester": "agents",
        "status": "pending",
        "transaction": "txn",
        "verb": "run",
    }
    store = SimpleNamespace(data={"requests": {"r": record}}, save=lambda: None)
    channel = MatrixChannel(SimpleNamespace(store=store), "person", {})
    channel.client, channel.room_id = room, "!room"
    return channel, record


def test_a_caller_is_known_by_user_and_not_by_process():
    ours, theirs = socket.socketpair()
    with ours, theirs:
        assert os.getpid() != os.getuid()
        assert peer_uid(ours) == os.getuid()


@pytest.mark.parametrize("key", ["\u2705", "\u2705\ufe0f"])
def test_a_check_mark_approves_only_the_message_under_it(key):
    assert react(key) == ("approved", "pending", ["$first"])


@pytest.mark.parametrize("key", ["\u274c", "\u274c\ufe0f"])
def test_a_cross_rejects(key):
    assert react(key) == ("rejected", "pending", [])


@pytest.mark.parametrize(
    "reaction",
    [
        {"key": "\U0001f44d"},
        {"key": "approved"},
        {"key": None},
        {"key": "\u2705", "sender": "@bot:example.org"},
        {"key": "\u2705", "to": "$other"},
        {"key": "\u2705", "to": None},
        {"key": "\u2705", "rel_type": "m.thread"},
    ],
)
def test_any_other_reaction_decides_nothing(reaction):
    assert react(**reaction) == ("pending", "pending", [])


def test_a_written_answer_decides_nothing():
    relation = {"m.in_reply_to": {"event_id": "$first"}}
    content = {"body": "approved", "m.relates_to": relation, "msgtype": "m.text"}
    event = {"content": content, "sender": PERSON, "type": "m.room.message"}
    assert decide(event) == ("pending", "pending", [])


def test_a_proposal_gets_both_marks_once():
    room = Room()
    channel, record = channel_with(room)
    for _ in range(2):
        asyncio.run(channel.publish())
        asyncio.run(channel.offer_reactions())
    kinds = [kind for kind, _ in room.sent.values()]
    assert kinds == ["m.room.message", "m.reaction", "m.reaction"]
    marks = [content["m.relates_to"] for _, content in list(room.sent.values())[1:]]
    assert [mark["key"] for mark in marks] == ["\u2705", "\u274c"]
    assert {mark["event_id"] for mark in marks} == {record["proposal_event"]}


def test_refused_marks_are_tried_again_and_the_proposal_stands():
    room = Room(refuse="M_LIMIT_EXCEEDED")
    channel, record = channel_with(room)
    asyncio.run(channel.publish())
    with pytest.raises(MatrixError):
        asyncio.run(channel.offer_reactions())
    assert record["proposal_event"] == "$txn"
    room.refuse = None
    asyncio.run(channel.offer_reactions())
    assert len(room.sent) == 3


def test_marks_that_are_already_there_count_as_sent():
    channel, record = channel_with(Room(refuse="M_DUPLICATE_ANNOTATION"))
    asyncio.run(channel.publish())
    asyncio.run(channel.offer_reactions())
    assert record["reactions_offered"]
