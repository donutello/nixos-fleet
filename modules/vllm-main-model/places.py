"""Keep the line for the main model's places, between nginx and the gateway.

The model answers a fixed number of requests at once. Each person has a place of their own, helper work has its own few,
and the rest are shared: by a person's further sessions and other callers first, then by the queues' workers, evenly
between the people. Whoever finds no place waits, where the gateway would refuse.
"""

import asyncio
import json
import os
from contextlib import asynccontextmanager
from dataclasses import dataclass, field

import aiohttp
from aiohttp import web

PERSON, GUEST, WORKER, HELPER = "person", "guest", "worker", "helper"
# They describe one connection, not the message, so each side sets its own.
HOP_HEADERS = {
    "connection",
    "content-length",
    "host",
    "keep-alive",
    "te",
    "trailer",
    "transfer-encoding",
    "upgrade",
}


@dataclass(eq=False)
class Request:
    owner: str
    kind: str
    granted: asyncio.Future = field(default_factory=lambda: asyncio.get_running_loop().create_future())
    place: str | None = None


class Places:
    def __init__(self, people, shared, helpers):
        self.people = set(people)
        self.shared = shared
        self.helpers = helpers
        self.waiting = []
        self.active = []

    def held(self, place, owner=None):
        return sum(
            request.place == place and owner in (None, request.owner) for request in self.active
        )

    def grant(self, request, place):
        self.waiting.remove(request)
        self.active.append(request)
        request.place = place
        if not request.granted.done():
            request.granted.set_result(None)

    def rank(self, request):
        """Who takes a free shared place first; a tie goes to whoever has waited longer."""
        half = self.shared / max(1, len(self.people))
        held = self.held("shared", request.owner) if request.owner in self.people else 0
        return held >= half, request.kind == WORKER, held

    def settle(self):
        for request in list(self.waiting):
            if request.kind == HELPER:
                if self.held("helper") < self.helpers:
                    self.grant(request, "helper")
            elif request.kind == PERSON and request.owner in self.people:
                if not self.held("own", request.owner):
                    self.grant(request, "own")
        while self.held("shared") < self.shared:
            line = [request for request in self.waiting if request.kind != HELPER]
            if not line:
                break
            self.grant(min(line, key=self.rank), "shared")

    @asynccontextmanager
    async def place(self, owner, kind):
        request = Request(owner, kind)
        self.waiting.append(request)
        self.settle()
        try:
            await request.granted
            yield request.place
        finally:
            # A caller that leaves may still be in the line, or have been given a place in the same moment.
            (self.waiting if request.place is None else self.active).remove(request)
            self.settle()


@dataclass
class Call:
    asked: bool = False
    answering: bool = False
    caller_gone: bool = False


class Gate:
    def __init__(self, upstream, models, places):
        self.upstream = upstream
        self.models = models
        self.places = places
        self.tasks = set()

    async def handle(self, request):
        body = await request.read()
        kind = None
        # Whatever type the caller names: the gateway reads the JSON of any.
        if request.method == "POST" and not request.content_type.startswith("multipart/"):
            try:
                kind = self.models.get(json.loads(body).get("model"))
            except (AttributeError, TypeError, ValueError):
                # The gateway says what is wrong with it.
                pass
        call = Call()
        if kind is None:
            return await self.forward(request, body, call)
        task = asyncio.create_task(self.serve(request, body, kind, call))
        self.tasks.add(task)
        task.add_done_callback(self.finished)
        try:
            return await asyncio.shield(task)
        except asyncio.CancelledError:
            # The gateway stops an answer it is sending, but the model goes on with one that hasn't begun, so that
            # request keeps its place until the answer comes.
            call.caller_gone = True
            if call.answering or not call.asked:
                task.cancel()
            raise

    def finished(self, task):
        self.tasks.discard(task)
        if not task.cancelled():
            # Whoever still waits for it gets the error; for a caller that has left there is nobody to tell.
            task.exception()

    async def serve(self, request, body, kind, call):
        async with self.places.place(request.headers.get("X-Token-Owner", ""), kind):
            call.asked = True
            return await self.forward(request, body, call)

    async def forward(self, request, body, call):
        headers = {
            name: value for name, value in request.headers.items() if name.lower() not in HOP_HEADERS
        }
        async with self.session.request(
            request.method,
            self.upstream + request.raw_path,
            allow_redirects=False,
            data=body,
            headers=headers,
        ) as answer:
            call.answering = True
            if call.caller_gone:
                return None
            response = web.StreamResponse(status=answer.status, reason=answer.reason)
            for name, value in answer.headers.items():
                if name.lower() not in HOP_HEADERS:
                    response.headers.add(name, value)
            await response.prepare(request)
            async for chunk in answer.content.iter_any():
                await response.write(chunk)
            await response.write_eof()
            return response

    async def lifetime(self, _app):
        # The callers' own limits hold; a slow answer may run for an hour.
        timeout = aiohttp.ClientTimeout(total=None, sock_connect=10)
        async with aiohttp.ClientSession(
            auto_decompress=False, connector=aiohttp.TCPConnector(limit=0), timeout=timeout
        ) as self.session:
            yield


def application(gate):
    # nginx decides how large a request may be.
    app = web.Application(client_max_size=0)
    app.cleanup_ctx.append(gate.lifetime)
    app.router.add_route("*", "/{path:.*}", gate.handle)
    return app


if __name__ == "__main__":
    settings = json.loads(os.environ["PLACES"])
    gate = Gate(
        settings["upstream"],
        settings["models"],
        Places(settings["people"], settings["shared"], settings["helpers"]),
    )
    # A caller that hangs up leaves the line at once.
    web.run_app(
        application(gate), access_log=None, handler_cancellation=True, host="127.0.0.1", port=settings["port"]
    )
