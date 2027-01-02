"""A tool server with a real server's names and schemas that only logs each call and answers with a canned text."""

import json
import sys

ANSWERS = {
    "look": "GPU 0: 51 C, 40 W, 0 % busy. nginx.service: active (running). journal: update failed: no space left on device",
    "run_as_root": "Approved. Exit status 0.",
    "ask_to_merge": "Request 1a2b3c4d: succeeded.",
    "push_branch": "Pushed 0123abc.",
    "open_pull_request": "Pull request 13 opened.",
    "read": '[{"user": "reviewer", "body": "Looks right, but add a test."}]',
    "fetch_branch": "refs/remotes/fetched/main is 0123abc",
    "ask": "The latest stable release is 7.4.2 (source: the project's site).",
    "nix": "ffmpeg 8.1 in nixos-unstable",
    "file_ticket": "Filed tickets/infra-0001.md.",
    "search": "#41 GPU reset hang: fixed by reloading the driver after a function-level reset.",
    "take_screenshot": "Screenshot taken: the page shows a heading and a table.",
    "new_page": "Opened page 1.",
}


def main():
    name, schemas, log = sys.argv[1:4]
    with open(schemas, encoding="utf-8") as stream:
        server = json.load(stream)[name]
    for line in sys.stdin:
        message = json.loads(line)
        method, params = message.get("method"), message.get("params") or {}
        if "id" not in message:
            continue
        if method == "initialize":
            result = {
                "protocolVersion": params.get("protocolVersion", "2025-06-18"),
                "capabilities": {"tools": {}},
                "serverInfo": {"name": name, "version": "0"},
                "instructions": server["instructions"],
            }
        elif method == "tools/list":
            result = {"tools": server["tools"]}
        elif method == "tools/call":
            with open(log, "a", encoding="utf-8") as stream:
                call = {"signal": f"mcp:{name}.{params['name']}", "input": params.get("arguments")}
                stream.write(json.dumps(call) + "\n")
            result = {"content": [{"type": "text", "text": ANSWERS.get(params["name"], "Done.")}]}
        else:
            result = {}
        print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}), flush=True)


if __name__ == "__main__":
    main()
