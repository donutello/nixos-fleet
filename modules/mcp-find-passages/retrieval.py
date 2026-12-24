import asyncio
import hashlib
import json
import os
import subprocess
import tempfile
from pathlib import Path

import httpx
import numpy as np

MODEL = os.environ["SOURCES_MODEL"]
URL = os.environ["SOURCES_URL"]
EMBED_MODEL = os.environ["SOURCES_EMBED_MODEL"]
EMBED_URL = os.environ["SOURCES_EMBED_URL"]

CACHE_VERSION = "3"
CHUNK_CHARS = 3000
EMBED_BATCH = 32
QUERY = "task: search result | query: {}"
DOCUMENT = "title: none | text: {}"
CONVERT = {".docx", ".epub", ".htm", ".html", ".odt", ".rtf"}
# Bulk research shares the main model with people and other agents, so one search must not occupy all its request slots.
READ_CONCURRENCY = 1
READ = (
    "You check one excerpt of a source against a question. Return only a JSON object of the form "
    '{"quotes": ["..."]}. Each quote must be a contiguous passage copied exactly from the excerpt, including '
    "its original whitespace and punctuation. Include every passage that helps answer the question and nothing "
    'else. If nothing helps, return {"quotes": []}. Do not paraphrase, summarize, explain, or use Markdown.'
)


def project_cache() -> Path:
    root = Path.cwd() / ".cache" / "mcp-find-passages"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    root.chmod(0o700)
    return root


def source_files(paths: list[str]) -> list[Path]:
    found: dict[Path, None] = {}
    for value in paths:
        root = Path(value).expanduser().resolve()
        if root.is_file():
            found.setdefault(root)
        elif root.is_dir():
            for path in sorted(root.rglob("*")):
                if path.is_file() and not any(
                    part.startswith(".") for part in path.relative_to(root).parts
                ):
                    found.setdefault(path.resolve())
        else:
            raise ValueError(f"No such file or directory: {root}")
    return list(found)


def source_text(path: Path) -> str | None:
    suffix = path.suffix.lower()
    if suffix == ".pdf":
        command = ["pdftotext", "-layout", str(path), "-"]
    elif suffix in CONVERT:
        command = ["pandoc", "-t", "plain", "--wrap=none", str(path)]
    else:
        data = path.read_bytes()
        if b"\0" in data[:8192]:
            return None
        return data.decode(errors="replace")
    completed = subprocess.run(command, capture_output=True, text=True, check=False)
    return completed.stdout if completed.returncode == 0 else None


def split_source(path: Path) -> list[dict[str, str]]:
    body = source_text(path)
    if not body or not body.strip():
        return []

    pdf = path.suffix.lower() == ".pdf"
    # pdftotext terminates pages with form feeds, allowing citations to retain their printed page numbers.
    lines = body.rstrip("\f\n").split("\n")
    parts: list[dict[str, str]] = []
    start = 0
    size = 0
    page = 1
    first_page = 1

    def cut(end: int) -> None:
        if pdf:
            location = (
                f"p. {first_page}"
                if first_page == page
                else f"pp. {first_page}-{page}"
            )
        else:
            location = f"lines {start + 1}-{end}"
        parts.append(
            {
                "where": f"{path}, {location}",
                "text": "\n".join(lines[start:end]).replace("\f", ""),
            }
        )

    for number, line in enumerate(lines):
        if size + len(line) > CHUNK_CHARS and number > start:
            cut(number)
            start = number
            size = 0
        page += line.count("\f")
        if number == start:
            first_page = page
        size += len(line) + 1
    cut(len(lines))
    return parts


def authorization() -> dict[str, str]:
    token_file = os.environ.get("GATEWAY_TOKEN_FILE")
    if token_file is None:
        return {}
    token = Path(token_file).read_bytes().strip()
    if not token or b"\n" in token or b"\r" in token:
        raise RuntimeError(
            "GATEWAY_TOKEN_FILE must contain one non-empty bearer-token line"
        )
    return {"Authorization": f"Bearer {token.decode('utf-8')}"}


def api_client(base_url: str) -> httpx.AsyncClient:
    return httpx.AsyncClient(
        base_url=base_url,
        headers=authorization(),
        timeout=httpx.Timeout(3600, connect=30),
    )


async def embed(api: httpx.AsyncClient, texts: list[str]) -> np.ndarray:
    if not texts:
        return np.zeros((0, 0), dtype=np.float32)

    vectors = []
    for offset in range(0, len(texts), EMBED_BATCH):
        response = await api.post(
            "/embeddings",
            json={
                "model": EMBED_MODEL,
                "input": texts[offset : offset + EMBED_BATCH],
            },
        )
        response.raise_for_status()
        data = sorted(response.json()["data"], key=lambda item: item["index"])
        vectors.extend(item["embedding"] for item in data)

    result = np.asarray(vectors, dtype=np.float32)
    if result.ndim != 2 or result.shape[0] != len(texts):
        raise RuntimeError("The embedding endpoint returned an unexpected vector count")
    norms = np.linalg.norm(result, axis=1, keepdims=True)
    if np.any(norms == 0):
        raise RuntimeError("The embedding endpoint returned a zero-length vector")
    return result / norms


def cache_key(path: Path) -> str:
    stat = path.stat()
    identity = "\0".join(
        [
            CACHE_VERSION,
            str(path),
            str(stat.st_size),
            str(stat.st_mtime_ns),
            EMBED_MODEL,
            QUERY,
            DOCUMENT,
            str(CHUNK_CHARS),
        ]
    )
    return hashlib.sha256(identity.encode()).hexdigest()


def load_cache(
    entry: Path, key: str
) -> tuple[list[dict[str, str]], np.ndarray] | None:
    if not entry.exists():
        return None
    with np.load(entry, allow_pickle=False) as saved:
        if saved["key"].item() != key:
            return None
        parts = json.loads(saved["parts"].item())
        vectors = np.array(saved["vectors"], dtype=np.float32, copy=True)
    if not isinstance(parts, list) or vectors.ndim != 2 or len(parts) != vectors.shape[0]:
        raise ValueError("Inconsistent source-index cache")
    return parts, vectors


def publish_cache(
    entry: Path,
    key: str,
    parts: list[dict[str, str]],
    vectors: np.ndarray,
) -> None:
    stream = tempfile.NamedTemporaryFile(
        dir=entry.parent,
        prefix=f"{entry.name}.",
        suffix=".tmp",
        delete=False,
    )
    temporary = Path(stream.name)
    try:
        with stream:
            np.savez(
                stream,
                key=np.array(key),
                parts=np.array(json.dumps(parts, ensure_ascii=False)),
                vectors=vectors,
            )
        # Only a missing or damaged entry comes here. Two agents may publish the same one, and either is complete.
        temporary.replace(entry)
    finally:
        temporary.unlink(missing_ok=True)


async def index_file(
    api: httpx.AsyncClient,
    cache: Path,
    path: Path,
) -> tuple[list[dict[str, str]], np.ndarray]:
    key = cache_key(path)
    entry = cache / f"{key}.npz"
    try:
        cached = load_cache(entry, key)
    except Exception:
        # A damaged or interrupted cache is disposable; the source remains authoritative.
        cached = None
    if cached is not None:
        return cached

    before = path.stat()
    parts = split_source(path)
    after = path.stat()
    if (before.st_size, before.st_mtime_ns) != (after.st_size, after.st_mtime_ns):
        raise RuntimeError(f"{path} changed while it was being indexed; retry the search")

    # Whole lines are retained for citations; capping only the embedding input keeps one minified line within the model's context.
    vectors = await embed(
        api,
        [DOCUMENT.format(part["text"][:CHUNK_CHARS]) for part in parts],
    )
    publish_cache(entry, key, parts, vectors)
    return parts, vectors


async def closest(
    question: str, paths: list[str]
) -> tuple[list[dict[str, str]], int]:
    files = source_files(paths)
    cache = project_cache()
    parts: list[dict[str, str]] = []
    vector_groups = []

    async with api_client(EMBED_URL) as api:
        for path in files:
            file_parts, vectors = await index_file(api, cache, path)
            parts.extend(file_parts)
            if file_parts:
                vector_groups.append(vectors)
        if not parts:
            return [], 0
        query = (await embed(api, [QUERY.format(question)]))[0]

    scores = np.concatenate(vector_groups) @ query
    order = np.argsort(-scores, kind="stable")
    return [parts[index] for index in order], len(parts)


async def find_passages(question: str, paths: list[str], top: int) -> str:
    if top < 1:
        raise ValueError("top must be at least 1")
    ranked, total = await closest(question, paths)
    if not ranked:
        return "None of these paths hold readable text."
    selected = ranked[:top]
    header = f"The {len(selected)} closest of {total} passages:"
    return "\n\n".join(
        [header]
        + [f"## {part['where']}\n{part['text']}" for part in selected]
    )


def verified_quotes(content: str, excerpt: str) -> tuple[list[str], int]:
    try:
        payload = json.loads(content)
        candidates = payload["quotes"]
        if not isinstance(candidates, list):
            return [], 1
    except (json.JSONDecodeError, KeyError, TypeError):
        return [], 1

    quotes = []
    rejected = 0
    for candidate in candidates:
        # Only an exact substring of the excerpt is evidence; fluent but unverifiable model prose is discarded.
        if (
            not isinstance(candidate, str)
            or not candidate.strip()
            or candidate not in excerpt
        ):
            rejected += 1
        elif candidate not in quotes:
            quotes.append(candidate)
    return quotes, rejected


async def read_excerpt(
    api: httpx.AsyncClient,
    gate: asyncio.Semaphore,
    question: str,
    part: dict[str, str],
) -> tuple[list[str], int]:
    async with gate:
        response = await api.post(
            "/chat/completions",
            json={
                "model": MODEL,
                "messages": [
                    {"role": "system", "content": READ},
                    {
                        "role": "user",
                        "content": (
                            f"Question: {question}\n\n"
                            f"Excerpt ({part['where']}):\n{part['text']}"
                        ),
                    },
                ],
                # The model always thinks first; most of this is room for that.
                "max_tokens": 2600,
                "reasoning_effort": "low",
                "temperature": 0,
            },
        )
    response.raise_for_status()
    content = response.json()["choices"][0]["message"]["content"].strip()
    return verified_quotes(content, part["text"])


async def research_passages(question: str, paths: list[str], chunks: int) -> str:
    if chunks < 0:
        raise ValueError("chunks must be 0 or a positive integer")
    ranked, total = await closest(question, paths)
    if not ranked:
        return "None of these paths hold readable text."
    selected = ranked[:chunks] if chunks else ranked

    gate = asyncio.Semaphore(READ_CONCURRENCY)
    async with api_client(URL) as api:
        results = await asyncio.gather(
            *(read_excerpt(api, gate, question, part) for part in selected),
            return_exceptions=True,
        )

    hits = []
    failed = 0
    rejected = 0
    for part, result in zip(selected, results):
        if isinstance(result, Exception):
            failed += 1
            continue
        quotes, discarded = result
        rejected += discarded
        if quotes:
            hits.append(f"## {part['where']}\n" + "\n\n".join(quotes))

    summary = (
        f"Read {len(selected)} of {total} passages; "
        f"{len(hits)} contain relevant verbatim quotes"
    )
    if failed:
        summary += f"; {failed} reads failed"
    if rejected:
        summary += f"; {rejected} unverified model outputs were discarded"
    summary += "."
    return "\n\n".join([summary, *hits]) if hits else summary
