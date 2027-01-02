import os
import subprocess
import tempfile
import unittest
from pathlib import Path


class ShellEnvironment(unittest.TestCase):
    def test_commands_load_and_a_launcher_script_passes_it_on(self):
        with tempfile.TemporaryDirectory() as directory:
            top = Path(directory)
            direnv = top / "direnv"
            direnv.write_text("#!/usr/bin/env bash\necho 'export PROBE=loaded'\n")
            script = top / "shell-environment.sh"
            source = Path(__file__).with_name("shell-environment.sh").read_text()
            script.write_text(source.replace("@direnv@", str(direnv)))
            launcher = top / "launcher"
            # Stands for the agent: what matters is that BASH_ENV reaches it, to be there for its commands' shells.
            launcher.write_text("#!/usr/bin/env bash\nexec printenv BASH_ENV\n")
            for program in (direnv, launcher):
                program.chmod(0o755)
            environment = {**os.environ, "BASH_ENV": str(script)}
            environment.pop("PROBE", None)
            agent = subprocess.run([str(launcher)], env=environment, capture_output=True, text=True)
            self.assertEqual(agent.stdout, f"{script}\n")
            command = ["bash", "-c", "echo ${PROBE-unset} ${BASH_ENV-unset}"]
            shell = subprocess.run(command, env=environment, capture_output=True, text=True, check=True)
            self.assertEqual(shell.stdout, "loaded unset\n")


if __name__ == "__main__":
    unittest.main()
