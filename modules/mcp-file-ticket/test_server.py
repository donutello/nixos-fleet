"""Run: python3 -m unittest discover modules/mcp-file-ticket"""

import importlib.util
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock


def load(folder):
    class Server:
        def __init__(self, name):
            pass

        def tool(self, **options):
            return lambda function: function

    fakes = {"mcp": types.ModuleType("mcp"), "mcp.server": types.ModuleType("mcp.server")}
    fakes["mcp.server"].MCPServer = Server
    spec = importlib.util.spec_from_file_location("server", Path(__file__).with_name("server.py"))
    module = importlib.util.module_from_spec(spec)
    with mock.patch.dict(sys.modules, fakes), mock.patch.dict(os.environ, {"TICKETS_FOLDER": folder}):
        spec.loader.exec_module(module)
    return module


class FileTicket(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name, "tickets")
        self.server = load(str(self.folder))

    def test_the_folder_and_an_open_ticket_are_made(self):
        self.server.file_ticket("Builds hang", "nix build never ends")
        [ticket] = self.folder.glob("*.md")
        text = ticket.read_text()
        self.assertIn(f"id: {ticket.stem}\nstatus: open\n", text)
        self.assertIn("# Builds hang\n", text)
        self.assertIn("nix build never ends", text)

    def test_the_same_title_adds_to_the_open_ticket(self):
        self.server.file_ticket("Builds hang", "first")
        self.server.file_ticket("Builds  hang", "second")
        [ticket] = self.folder.glob("*.md")
        self.assertIn("first", ticket.read_text())
        self.assertIn("second", ticket.read_text())

    def test_a_closed_ticket_stays_closed(self):
        self.server.file_ticket("Builds hang", "first")
        [ticket] = self.folder.glob("*.md")
        ticket.write_text(ticket.read_text().replace("status: open", "status: closed"))
        self.server.file_ticket("Builds hang", "again")
        self.assertEqual(len(list(self.folder.glob("*.md"))), 2)

    def test_an_empty_report_is_refused(self):
        self.assertIn("Not filed", self.server.file_ticket("Builds hang", " "))
        self.assertFalse(self.folder.exists())


if __name__ == "__main__":
    unittest.main()
