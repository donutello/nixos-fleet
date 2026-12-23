from mcp.server.mcpserver import MCPServer
from retrieval import find_passages, research_passages

PATHS = (
    " `paths` are files or directories, searched recursively: text, code, PDF, DOCX, ODT, EPUB, HTML."
    " The first search over new or changed files embeds them, which takes a while for large ones."
)

server = MCPServer("find-passages")


@server.tool(
    description="The passages of the given files closest in meaning to a question, best first."
    " Similarity alone: read them and judge for yourself, or use `read` when missing something would matter." + PATHS,
    structured_output=False,
)
async def find(question: str, paths: list[str], top: int = 8) -> str:
    return await find_passages(question, paths, top)


@server.tool(
    description="Find what the given files say about a question, so you can answer from them rather than from memory."
    " A model reads each of the `chunks` passages closest to the question and returns only verbatim quotes verified"
    " against those passages. Slower than `find`, but it misses less. Set `chunks` to 0 to read every passage, which is slow but misses nothing." + PATHS,
    structured_output=False,
)
async def read(question: str, paths: list[str], chunks: int = 32) -> str:
    return await research_passages(question, paths, chunks)


if __name__ == "__main__":
    server.run()
