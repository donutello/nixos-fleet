"""python3 -m pytest test_places.py (needs pytest and aiohttp)"""

import asyncio

import aiohttp
from aiohttp import web
from places import GUEST, HELPER, PERSON, WORKER, Gate, Places, application

MODELS = {"main": PERSON, "worker": WORKER, "helper": HELPER}


async def enter(places, owner, kind):
    """Ask for a place and hold it until `leave` is called."""
    leave, inside = asyncio.Event(), asyncio.Event()

    async def hold():
        async with places.place(owner, kind):
            inside.set()
            await leave.wait()

    task = asyncio.create_task(hold())
    await asyncio.sleep(0)
    await asyncio.sleep(0)

    async def out():
        leave.set()
        await task
        await asyncio.sleep(0)

    return inside.is_set, out, task


def line():
    return Places(["ann", "bob"], shared=4, helpers=2)


def test_own_place_is_free_when_the_queues_are_full():
    async def run():
        places = line()
        workers = [await enter(places, owner, WORKER) for owner in ["ann", "bob"] * 4]
        assert sum(inside() for inside, _, _ in workers) == 4
        for person in ("ann", "bob"):
            inside, _, _ = await enter(places, person, PERSON)
            assert inside()

    asyncio.run(run())


def test_workers_share_evenly_and_one_box_may_have_all():
    async def run():
        places = line()
        ann = [await enter(places, "ann", WORKER) for _ in range(6)]
        assert sum(inside() for inside, _, _ in ann) == 4
        bob = [await enter(places, "bob", WORKER) for _ in range(3)]
        for _, out, _ in ann[:2]:
            await out()
        assert [inside() for inside, _, _ in bob] == [True, True, False]
        assert not ann[4][0]()

    asyncio.run(run())


def test_second_session_goes_before_workers_but_not_past_a_half():
    async def run():
        places = line()
        running = [await enter(places, owner, WORKER) for owner in ["ann", "ann", "bob", "bob"]]
        waiting = await enter(places, "bob", WORKER)
        await enter(places, "ann", PERSON)
        second = await enter(places, "ann", PERSON)
        await running[0][1]()
        assert second[0]() and not waiting[0]()
        third = await enter(places, "ann", PERSON)
        await running[2][1]()
        assert waiting[0]() and not third[0]()

    asyncio.run(run())


def test_guest_goes_before_workers():
    async def run():
        places = line()
        running = [await enter(places, "ann", WORKER) for _ in range(4)]
        worker = await enter(places, "bob", WORKER)
        guest = await enter(places, "professor", PERSON)
        await running[0][1]()
        assert guest[0]() and not worker[0]()

    asyncio.run(run())


def test_helpers_keep_to_their_two_and_leaving_the_line_costs_nothing():
    async def run():
        places = line()
        helpers = [await enter(places, "ann", HELPER) for _ in range(3)]
        assert [inside() for inside, _, _ in helpers] == [True, True, False]
        helpers[2][2].cancel()
        await asyncio.sleep(0)
        await asyncio.sleep(0)
        assert not places.waiting
        await helpers[0][1]()
        assert places.held("helper") == 1

    asyncio.run(run())


async def serve(app):
    runner = web.AppRunner(app, handler_cancellation=True)
    await runner.setup()
    site = web.TCPSite(runner, "127.0.0.1", 0)
    await site.start()
    return runner, f"http://127.0.0.1:{site._server.sockets[0].getsockname()[1]}"


def test_the_gate_streams_and_frees_the_place_of_a_caller_that_hangs_up():
    async def run():
        stopped = asyncio.Event()

        async def model(request):
            body = await request.json()
            response = web.StreamResponse(headers={"X-Model": body["model"]})
            await response.prepare(request)
            await response.write(b"first")
            if body.get("long"):
                try:
                    await asyncio.sleep(30)
                finally:
                    stopped.set()
            await response.write(b" last")
            return response

        upstream = web.Application()
        upstream.router.add_post("/v1/chat/completions", model)
        model_runner, address = await serve(upstream)
        places = Places(["ann"], shared=0, helpers=0)
        gate_runner, gate = await serve(application(Gate(address, MODELS, places)))
        url, headers = f"{gate}/v1/chat/completions", {"X-Token-Owner": "ann"}
        async with aiohttp.ClientSession(headers=headers) as session:
            async with session.post(url, json={"model": "main", "long": True}) as answer:
                assert await answer.content.readany() == b"first"
                assert places.held("own") == 1
                answer.close()
            await asyncio.wait_for(stopped.wait(), 5)
            async with asyncio.timeout(5):
                async with session.post(url, json={"model": "main"}) as answer:
                    assert (answer.headers["X-Model"], await answer.read()) == ("main", b"first last")
                async with session.post(url, json={"model": "another"}) as answer:
                    assert await answer.read() == b"first last"
        assert not places.active
        await gate_runner.cleanup()
        await model_runner.cleanup()

    asyncio.run(run())


def test_a_request_the_model_still_works_on_keeps_its_place():
    async def run():
        asked, answer_now = [], asyncio.Event()

        async def model(request):
            asked.append(await request.json())
            await asyncio.shield(answer_now.wait())
            return web.Response(text="done")

        upstream = web.Application()
        upstream.router.add_post("/v1/chat/completions", model)
        model_runner, address = await serve(upstream)
        places = Places(["ann"], shared=0, helpers=0)
        gate_runner, gate = await serve(application(Gate(address, MODELS, places)))
        url, headers = f"{gate}/v1/chat/completions", {"X-Token-Owner": "ann"}
        async with aiohttp.ClientSession(headers=headers) as session:

            async def ask():
                async with session.post(url, json={"model": "main"}) as answer:
                    return await answer.text()

            async def hang_up(task):
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)
                await asyncio.sleep(0.1)

            first = asyncio.create_task(ask())
            await asyncio.sleep(0.1)
            waiting = asyncio.create_task(ask())
            await asyncio.sleep(0.1)
            await hang_up(first)
            assert places.held("own") == 1 and len(asked) == 1
            await hang_up(waiting)
            last = asyncio.create_task(ask())
            await asyncio.sleep(0.1)
            assert len(asked) == 1
            answer_now.set()
            assert await asyncio.wait_for(last, 5) == "done"
            assert len(asked) == 2
        assert not places.active
        await gate_runner.cleanup()
        await model_runner.cleanup()

    asyncio.run(run())


def test_a_watch_on_a_persons_token_leaves_their_place_free():
    async def run():
        places = line()
        for _ in range(4):
            await enter(places, "ann", GUEST)
        waiting = await enter(places, "ann", GUEST)
        person = await enter(places, "ann", PERSON)
        assert person[0]() and not waiting[0]()

    asyncio.run(run())
