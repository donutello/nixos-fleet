"""Run: python3 -m unittest discover modules/devbox-sites"""

import asyncio
import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("site_sync", Path(__file__).with_name("site-sync.py"))
site_sync = importlib.util.module_from_spec(spec)
spec.loader.exec_module(site_sync)


class Stopping(unittest.IsolatedAsyncioTestCase):
    async def test_a_start_waits_for_the_stop_under_way(self):
        events = []
        exited = asyncio.Event()

        class Process:
            returncode = 0

            async def wait(self):
                await exited.wait()

        class Site(site_sync.Supervisor):
            def __init__(self):
                self.site = {}
                self.process = Process()
                self.start_lock = asyncio.Lock()
                self.backend_socket = self.agent_socket = Path("/nonexistent/socket")

            def signal_backend(self, process, number):
                pass

            async def start_backend(self):
                events.append("started")

            async def wait_until_ready(self):
                pass

            def secure_agent_socket(self):
                pass

        site = Site()
        stop = asyncio.create_task(site.stop_backend())
        await asyncio.sleep(0)
        start = asyncio.create_task(site.ensure_started())
        await asyncio.sleep(0)
        self.assertEqual(events, [])
        exited.set()
        await asyncio.gather(stop, start)
        self.assertEqual(events, ["started"])


if __name__ == "__main__":
    unittest.main()
