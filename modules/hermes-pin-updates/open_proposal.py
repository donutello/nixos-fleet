"""open-proposal TITLE < description: opens this run's pull request, or updates it if it is open, and prints its address.

Works on GitHub and on a Forgejo. The repository and the branches come from the environment the run sets.
"""

import json
import os
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: open-proposal TITLE < description")
    title, body = sys.argv[1], sys.stdin.read()
    host = os.environ["UPKEEP_REPOSITORY_HOST"]
    path = os.environ["UPKEEP_REPOSITORY_PATH"]
    base = os.environ["UPKEEP_BASE_BRANCH"]
    head = os.environ["UPKEEP_PROPOSAL_BRANCH"]

    if host == "github.com":
        target = ["--repo", path, "--title", title, "--body-file", "-"]
        found = json.loads(
            subprocess.check_output(
                ["gh", "pr", "list", "--repo", path, "--head", head, "--json", "number"]
            )
        )
        command = (
            ["gh", "pr", "edit", str(found[0]["number"]), *target]
            if found
            else ["gh", "pr", "create", "--base", base, "--head", head, *target]
        )
        subprocess.run(command, input=body, text=True, check=True)
        return

    token = Path(os.environ["UPKEEP_FORGE_TOKEN_FILE"]).read_text(encoding="utf-8").strip()
    api = os.environ["UPKEEP_REPOSITORY_URL"].removesuffix(path + ".git") + "api/v1"

    def forge(method, tail, payload=None):
        request = urllib.request.Request(
            f"{api}/repos/{path}{tail}",
            data=None if payload is None else json.dumps(payload).encode(),
            headers={"Authorization": f"token {token}", "Content-Type": "application/json"},
            method=method,
        )
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)

    try:
        try:
            pull = forge("GET", f"/pulls/{base}/{head}")
        except urllib.error.HTTPError as error:
            if error.code != 404:
                raise
            pull = {}
        if pull.get("state") == "open":
            pull = forge("PATCH", f"/pulls/{pull['number']}", {"title": title, "body": body})
        else:
            pull = forge("POST", "/pulls", {"title": title, "body": body, "base": base, "head": head})
    except urllib.error.HTTPError as error:
        sys.exit(f"the forge answered {error.code}: {error.read().decode(errors='replace')[:500]}")
    print(pull["html_url"])


main()
