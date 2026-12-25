"""Run: python3 -m unittest discover modules/mcp-look-at-servers"""

import importlib.util
import json
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock


def load():
    class Server:
        def __init__(self, name):
            pass

        def tool(self, **options):
            return lambda function: function

    package = types.ModuleType("mcp")
    server = types.ModuleType("mcp.server")
    server.MCPServer = Server
    servers = {"ours": {"readonlyShell": True}, "theirs": {"readonlyShell": False}}
    with tempfile.TemporaryDirectory() as folder:
        listing = Path(folder) / "servers.json"
        listing.write_text(json.dumps(servers))
        environment = {"SERVERS": str(listing), "SERVERS_LOGIN": "ann-agents"}
        with mock.patch.dict(os.environ, environment), mock.patch.dict(sys.modules, {"mcp": package, "mcp.server": server}):
            spec = importlib.util.spec_from_file_location("server", Path(__file__).with_name("server.py"))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
    return module


class RunAsRoot(unittest.TestCase):
    def sent(self, name, line):
        module = load()
        with mock.patch.object(module, "ask", return_value="") as ask:
            module.run_as_root(name, line)
        return ask.call_args.args

    def test_a_server_the_fleet_runs_asks_for_approval(self):
        self.assertEqual(self.sent("ours", "id"), ("ours", "request ours run-as-root-ann id"))

    def test_a_server_the_fleet_does_not_run_runs_at_once(self):
        self.assertEqual(self.sent("theirs", "id; id"), ("theirs", "sudo -n sh -c 'id; id'"))


if __name__ == "__main__":
    unittest.main()
