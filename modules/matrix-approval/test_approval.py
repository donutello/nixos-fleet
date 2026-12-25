"""python3 -m pytest test_approval.py (needs pytest)"""

import asyncio
import os
import socket
from types import SimpleNamespace

import pytest
from approval import (
    ApprovalError,
    ApprovalService,
    MatrixChannel,
    MatrixError,
    peer_uid,
    proposal_message,
)

PERSON = "@person:example.org"


def decide(event):
    """The states of two open requests after one event in their room."""
    requests = {
        name: {
            "approver": PERSON,
            "channel": "person",
            "proposal_event": f"${name}",
            "request": name,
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


def request(*arguments):
    return {
        "arguments": list(arguments),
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


def channel_with(room):
    record = request("systemctl restart x")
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


def test_a_shell_line_is_shown_whole_and_unquoted():
    line = """bash -c 'a && b' > "$x" """
    message = proposal_message(request(line))
    assert line in message["body"]
    shown = "bash -c &#x27;a & & b&#x27; &gt; &quot;$x&quot; "
    shown = shown.replace("& & ", "<span>&amp;</span>" * 2 + " ")
    assert f"<code>{shown}</code>" in message["formatted_body"]


def test_an_entity_in_a_line_is_never_whole_in_the_message():
    message = proposal_message(request("echo &#x202e;"))
    assert "<span>&amp;</span>#x202e;" in message["formatted_body"]


def test_a_line_cannot_draw_its_own_message():
    message = proposal_message(request("x</code></p><p>harmless"))
    assert message["formatted_body"].count("<p>") == 3


def test_several_arguments_stay_apart():
    message = proposal_message(request("forgejo", "a b", "2"))
    assert "<code>forgejo &#x27;a b&#x27; 2</code>" in message["formatted_body"]


def test_a_request_too_long_for_matrix_is_refused():
    command = {
        "arguments": [{"name": "line", "pattern": ".+"}],
        "argv": ["{line}"],
        "channel": "person",
        "description": "Run a line",
    }
    requests = {}
    service = SimpleNamespace(
        commands={"server/run": command},
        configuration={"channels": {"person": {"approver": PERSON}}},
        requesters_by_uid={1: {"box": None, "channel": "person", "name": "agents"}},
        store=SimpleNamespace(data={"requests": requests}, save=lambda: None),
    )
    payload = {"host": "server", "verb": "run"}
    with pytest.raises(ApprovalError, match="too long"):
        ApprovalService.submit(service, 1, {**payload, "arguments": ["&" * 20_000]})
    assert not requests
    ApprovalService.submit(service, 1, {**payload, "arguments": ["x" * 20_000]})
    assert len(requests) == 1


def test_a_request_from_a_box_waits_for_the_approver(capsys):
    command = {
        "arguments": [],
        "argv": ["true"],
        "channel": "person",
        "description": "Run a line",
        # What used to let a box skip the question; nothing may read it.
        "unattended": {"work": True},
    }
    requests, ran = {}, []
    service = SimpleNamespace(
        commands={"server/run": command},
        configuration={"channels": {"person": {"approver": PERSON}}},
        execute=lambda record: record["request"],
        requesters_by_uid={1: {"box": "work", "channel": "person", "name": "agents"}},
        spawn=ran.append,
        store=SimpleNamespace(data={"requests": requests}, save=lambda: None),
    )
    payload = {"arguments": [], "host": "server", "verb": "run"}
    request_id = ApprovalService.submit(service, 1, payload)["request"]
    assert requests[request_id]["status"] == "pending"
    assert ran == []

    requests[request_id]["proposal_event"] = "$proposal"
    relation = {"event_id": "$proposal", "key": "\u2705", "rel_type": "m.annotation"}
    event = {"content": {"m.relates_to": relation}, "event_id": "$answer", "sender": PERSON, "type": "m.reaction"}
    ApprovalService.consider(service, "person", event)
    assert ran == [request_id]
    assert f"approval {request_id}: approve by {PERSON}, event $answer" in capsys.readouterr().err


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
