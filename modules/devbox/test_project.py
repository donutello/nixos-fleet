import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import project


class RefreshAll(unittest.TestCase):
    def test_every_workspace_is_refreshed_and_one_failure_stops_nothing(self):
        with tempfile.TemporaryDirectory() as directory:
            top = Path(directory)
            for name in ("area/one", "area/broken", "area/outer", "area/outer/inner", "area/old"):
                (top / name / ".agents").mkdir(parents=True)
                if name != "area/old":
                    (top / name / ".agents" / "workspace.md").write_text("")
            seen = []

            def refresh(root, configuration):
                if root.name == "broken":
                    raise project.ProjectError("no")
                seen.append(str(root.relative_to(top)))

            errors = io.StringIO()
            with mock.patch.object(project, "refresh", refresh), contextlib.redirect_stderr(errors):
                project.refresh_all({"workspace": directory})
            self.assertEqual(sorted(seen), ["area/one", "area/outer", "area/outer/inner"])
            self.assertIn("broken: no", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
