"""Run: python3 -m unittest discover modules/harmonia-cache"""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("keep-container-roots.sh")


class KeepContainerRoots(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.store = self.root / "store"
        self.links = self.root / "links"
        self.box = self.root / "box"
        for name in ("aaa-shell", "bbb-python"):
            (self.store / name / "bin").mkdir(parents=True)
        (self.box / "project" / ".venv").mkdir(parents=True)

    def run_script(self, *folders):
        return subprocess.run(
            ["bash", "-euo", "pipefail", SCRIPT, self.links, self.store, *folders],
            capture_output=True,
            check=False,
        )

    def kept(self):
        return sorted(os.listdir(self.links))

    def test_keeps_what_a_box_links_to(self):
        (self.box / "project" / "profile").symlink_to(self.store / "aaa-shell")
        (self.box / "project" / ".venv" / "python").symlink_to(self.store / "bbb-python" / "bin")
        (self.box / "gone").symlink_to(self.store / "ccc-collected")
        (self.box / "elsewhere").symlink_to("/etc/hostname")
        result = self.run_script(self.box, self.root / "missing")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.kept(), ["aaa-shell", "bbb-python"])

    def test_drops_a_root_nothing_links_to_any_more(self):
        link = self.box / "profile"
        link.symlink_to(self.store / "aaa-shell")
        self.run_script(self.box)
        link.unlink()
        self.assertEqual(self.run_script(self.box).returncode, 0)
        self.assertEqual(self.kept(), [])

    @unittest.skipIf(os.geteuid() == 0, "root reads every folder")
    def test_an_unreadable_folder_fails_and_keeps_the_last_list(self):
        (self.box / "profile").symlink_to(self.store / "aaa-shell")
        self.run_script(self.box)
        locked = self.box / "project"
        locked.chmod(0)
        self.addCleanup(locked.chmod, 0o755)
        self.assertNotEqual(self.run_script(self.box).returncode, 0)
        self.assertEqual(self.kept(), ["aaa-shell"])


if __name__ == "__main__":
    unittest.main()
