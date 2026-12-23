#!/usr/bin/env python3
"""Waits until every check of a pull request has finished, then prints why the failed ones failed.

  checks.py [NUMBER] [--minutes 30] [--lines 40]

Run it inside the repository. Without a number it takes the open pull request of the current branch. Works on GitHub
(gh) and on Forgejo (tea). Exit: 0 all passed, 1 something failed, 2 still running when the time was up, 3 there are no
checks, 4 the script itself couldn't go on.
"""
import argparse
import json
import re
import subprocess
import sys
import time

GRACE = 60  # seconds a forge may take to register the checks of a new commit
EVERY = 10


def stop(why):
    print(why, file=sys.stderr)
    raise SystemExit(4)


def run(*command):
    done = subprocess.run(command, capture_output=True, text=True)
    if done.returncode:
        stop(f"{' '.join(command[:3])}: {(done.stderr or done.stdout).strip()[:400]}")
    return done.stdout


def git(*args):
    return run("git", *args).strip()


class GitHub:
    BUCKETS = {"pass": "passed", "skipping": "passed", "pending": "running"}

    def __init__(self, number):
        pull = json.loads(run("gh", "pr", "view", *([number] if number else []), "--json", "number,headRefOid"))
        self.number, self.commit = str(pull["number"]), pull["headRefOid"]

    def checks(self):
        # gh exits with an error when a check failed, is running, or when there is none.
        command = ["gh", "pr", "checks", self.number, "--json", "name,bucket,link"]
        done = subprocess.run(command, capture_output=True, text=True)
        if not done.stdout.strip():
            if "no checks" in done.stderr:
                return []
            stop(f"gh pr checks: {done.stderr.strip()[:400]}")
        return [(c["name"], self.BUCKETS.get(c["bucket"], "failed"), c["link"]) for c in json.loads(done.stdout)]

    def logs(self, failed):
        for name, _, link in failed:
            job = re.search(r"/actions/runs/\d+/job/(\d+)", link or "")
            if job:
                yield name, run("gh", "run", "view", "--job", job[1], "--log-failed")
            else:
                yield name, f"not run by GitHub Actions, see {link}"


class Forgejo:
    STATES = {"success": "passed", "warning": "passed", "skipped": "passed", "pending": "running"}

    def __init__(self, number):
        if number:
            pull = self.api(f"pulls/{number}")
        else:
            branch = git("branch", "--show-current")
            pull = next((p for p in self.api("pulls?state=open&limit=50") if p["head"]["ref"] == branch), None)
            if not pull:
                stop(f"no open pull request from the branch {branch}")
        self.number, self.commit = str(pull["number"]), pull["head"]["sha"]

    @staticmethod
    def api(path):
        answer = json.loads(run("tea", "api", "repos/{owner}/{repo}/" + path))
        if isinstance(answer, dict) and set(answer) <= {"message", "url", "errors"}:
            stop(f"{path}: {answer.get('message')}")
        return answer

    def checks(self):
        found = self.api(f"commits/{self.commit}/status?limit=50").get("statuses") or []
        return [(c["context"], self.STATES.get(c["status"], "failed"), c["target_url"]) for c in found]

    def logs(self, failed):
        shown = 0
        for one in self.api(f"actions/runs?head_sha={self.commit}&limit=50")["workflow_runs"]:
            for job in self.api(f"actions/runs/{one['id']}/jobs"):
                if job["status"] == "failure":
                    shown += 1
                    log = run("tea", "api", "repos/{owner}/{repo}/actions/jobs/%s/logs" % job["id"])
                    yield f"{job['name']} ({one['event']})", log
        if not shown:
            for name, _, link in failed:
                yield name, f"no log on the forge, see {link}"


def readable(log):
    """The log without colours, times and gh's columns, up to its last error: after that come only clean-up steps."""
    lines = []
    for line in log.splitlines():
        line = re.sub(r"\x1b\[[\d;]*m", "", line)
        line = re.sub(r"^(?:[^\t]*\t[^\t]*\t)?\ufeff?\d{4}-\d\d-\d\dT[\d:.]+Z ?", "", line)
        lines.append(line)
    errors = [i for i, line in enumerate(lines) if line.startswith("##[error]")]
    return lines[: errors[-1] + 1] if errors else lines


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("number", nargs="?")
    ap.add_argument("--minutes", type=float, default=30)
    ap.add_argument("--lines", type=int, default=40)
    a = ap.parse_args()
    forge = (GitHub if re.search(r"[/@]github\.com[:/]", git("remote", "get-url", "origin")) else Forgejo)(a.number)
    if forge.commit != git("rev-parse", "HEAD"):
        print(f"note: the pull request is at {forge.commit[:9]}, not where this folder is: did you push?")
    start = time.monotonic()
    while True:
        checks = forge.checks()
        waited = time.monotonic() - start
        running = [name for name, state, _ in checks if state == "running"]
        if checks and not running:
            break
        if not checks and waited > GRACE:
            print(f"#{forge.number} at {forge.commit[:9]}: no checks")
            return 3
        if waited > a.minutes * 60:
            print(f"#{forge.number}: still running after {a.minutes:g} minutes: {', '.join(running)}")
            return 2
        time.sleep(EVERY)
    failed = [c for c in checks if c[1] == "failed"]
    print(f"#{forge.number} at {forge.commit[:9]}: {len(checks) - len(failed)} passed, {len(failed)} failed")
    for name, log in forge.logs(failed) if failed else ():
        lines = readable(log)
        print(f"\n=== {name}, the last {min(a.lines, len(lines))} of {len(lines)} lines")
        print("\n".join(lines[-a.lines:]))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
