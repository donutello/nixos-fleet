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


class Create(unittest.TestCase):
    def test_a_relative_path_is_under_the_workspace_and_is_opened(self):
        configuration = {"workspace": "/workspace"}
        with (
            mock.patch("sys.argv", ["project", "create", "personal/new", "new"]),
            mock.patch.object(project, "load_configuration", return_value=configuration),
            mock.patch.object(project, "create_workspace") as create,
            mock.patch.object(project.subprocess, "run", side_effect=[None, OSError("no server")]) as run,
            contextlib.redirect_stdout(io.StringIO()),
            contextlib.redirect_stderr(io.StringIO()) as errors,
        ):
            self.assertEqual(project.main(), 0)
        self.assertEqual(create.call_args.args[0], Path("/workspace/personal/new"))
        self.assertEqual(
            [call.args[0] for call in run.call_args_list],
            [
                ["direnv", "allow", "/workspace/personal/new"],
                ["t3", "project", "add", "/workspace/personal/new", "--title", "new"],
            ],
        )
        self.assertIn("t3 project add", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
