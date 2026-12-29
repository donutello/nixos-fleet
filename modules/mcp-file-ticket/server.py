import os
import re
import secrets
from datetime import datetime, timezone
from pathlib import Path

from mcp.server import MCPServer

FOLDER = Path(os.environ["TICKETS_FOLDER"])
LIMIT = 20000

mcp = MCPServer("file-ticket")


def open_ticket(title: str) -> Path | None:
    for path in sorted(FOLDER.glob("*.md")):
        text = path.read_text(errors="replace")
        if re.search(r"^status: (open|in_progress)$", text, re.M) and f"\n# {title}\n" in text:
            return path
    return None


@mcp.tool()
def file_ticket(title: str, report: str) -> str:
    """File a ticket about the fleet's infrastructure: a box, a server, a service, a tool server, the network or a build
    is broken or in your way, and fixing it isn't your current task. Say in the report what failed, the command and its
    output, and what it blocked, never a secret. Then tell your person you filed it. If you were handed a task by another
    session, put the problem in your answer instead. A title that an open ticket already has adds your report to it.
    """
    title = " ".join(title.split())
    report = report.strip()
    if not title or not report or len(title) > 200 or len(report) > LIMIT:
        return f"Not filed: give a title of up to 200 characters and a report of up to {LIMIT}."
    now = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    note = f"**{now}**\n\nReported from {Path.cwd()}:\n\n{report}\n"
    FOLDER.mkdir(parents=True, exist_ok=True)
    existing = open_ticket(title)
    if existing:
        with existing.open("a") as stream:
            stream.write(f"\n{note}")
        return f"Added to the open ticket {existing}."
    name = f"infra-{secrets.token_hex(2)}"
    path = FOLDER / f"{name}.md"
    with path.open("x") as stream:
        stream.write(
            f"---\nid: {name}\nstatus: open\ndeps: []\nlinks: []\ncreated: {now}\ntype: bug\npriority: 2\n---\n"
            f"# {title}\n\n## Notes\n\n{note}"
        )
    return f"Filed {path}."


if __name__ == "__main__":
    mcp.run()
