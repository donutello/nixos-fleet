import base64
import math
import mimetypes
import os
import subprocess
import tempfile
from pathlib import Path

import httpx
from mcp.server import MCPServer

BASE_URL = os.environ["VIDEO_BASE_URL"]
FFMPEG = os.environ["FFMPEG"]
FFPROBE = os.environ["FFPROBE"]
MAX_FRAMES_PER_REQUEST = 999
MODEL = os.environ["VIDEO_MODEL"]
# A gateway answer may legitimately stream for an hour.
REQUEST_TIMEOUT = 3600

mcp = MCPServer("look-at-video")


def gateway_token() -> str:
    token_file = os.environ.get("GATEWAY_TOKEN_FILE")
    if not token_file:
        raise RuntimeError(
            "GATEWAY_TOKEN_FILE must name the file containing the caller's "
            "bare AI-gateway token"
        )
    value = Path(token_file).read_bytes().rstrip(b"\r\n")
    if not value or b"\n" in value or b"\r" in value:
        raise RuntimeError(f"{token_file} must contain one non-empty token line")
    return value.decode("ascii")


def image_part(path: Path) -> dict:
    mime = mimetypes.guess_type(path.name)[0]
    if mime is None or not mime.startswith("image/"):
        raise ValueError(f"{path} is not a recognized image file")
    data = base64.b64encode(path.read_bytes()).decode("ascii")
    return {
        "type": "image_url",
        "image_url": {"url": f"data:{mime};base64,{data}"},
    }


def ask(paths: list[Path], prompt: str) -> str:
    content = [image_part(path) for path in paths]
    content.append({"type": "text", "text": prompt})
    with httpx.Client(base_url=BASE_URL, timeout=REQUEST_TIMEOUT) as client:
        response = client.post(
            "/chat/completions",
            headers={"Authorization": f"Bearer {gateway_token()}"},
            json={
                "model": MODEL,
                "messages": [{"role": "user", "content": content}],
            },
        )
    response.raise_for_status()
    answer = response.json()["choices"][0]["message"]["content"]
    if not isinstance(answer, str):
        raise RuntimeError("The model returned no text answer")
    return answer.strip()


def resolve(path: str) -> Path:
    source = Path(path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"No such file: {source}")
    return source


def run(arguments: list[str]) -> subprocess.CompletedProcess:
    result = subprocess.run(arguments, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        detail = result.stderr.strip() or f"exit status {result.returncode}"
        raise RuntimeError(f"{Path(arguments[0]).name} failed: {detail}")
    return result


def duration(source: Path) -> float:
    result = run(
        [
            FFPROBE,
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
            str(source),
        ]
    )
    try:
        value = float(result.stdout.strip())
    except ValueError as error:
        raise ValueError(
            f"The duration of {source} is unknown; supply an explicit end second"
        ) from error
    if not math.isfinite(value) or value <= 0:
        raise ValueError(f"{source} has no usable video duration")
    return value


def project_directory() -> Path:
    configured = os.environ.get("CLAUDE_PROJECT_DIR")
    root = Path(configured) if configured else Path.cwd()
    root = root.expanduser().resolve()
    if not root.is_dir():
        raise RuntimeError(f"The project directory does not exist: {root}")
    return root


def extract_frame(source: Path, at: float, output: Path) -> None:
    # The main model reads pictures, so video decoding stays on the caller's machine.
    run(
        [
            FFMPEG,
            "-nostdin",
            "-v",
            "error",
            "-ss",
            f"{at:.6f}",
            "-i",
            str(source),
            "-map",
            "0:v:0",
            "-frames:v",
            "1",
            "-an",
            "-sn",
            "-dn",
            "-n",
            str(output),
        ]
    )
    if not output.is_file():
        raise RuntimeError(f"No video frame could be decoded at {at:.3f} seconds")


@mcp.tool()
def look(
    path: str,
    question: str,
    frame_count: int,
    start: float = 0.0,
    end: float | None = None,
) -> str:
    """Answer a real question about a local video clip from sampled frames.

    Frames are decoded locally and embedded in the request to the main model;
    the model is never given a media URL to fetch. Choose enough frames to
    follow the action without spending the model's context on near-duplicates.
    The answer is a lead to check, not a final visual verification.

    Args:
        path: The clip, relative to the current directory or absolute.
        question: What you need to know or read from it.
        frame_count: How many evenly spaced frames to sample, from 1 to 999.
        start: The first second of the span to sample.
        end: The end second; by default, sample through the end of the clip.
    """
    source = resolve(path)
    if not question.strip():
        raise ValueError("The question must not be empty")
    if not isinstance(frame_count, int) or isinstance(frame_count, bool):
        raise ValueError("frame_count must be an integer")
    if not 1 <= frame_count <= MAX_FRAMES_PER_REQUEST:
        raise ValueError(
            f"frame_count must be between 1 and {MAX_FRAMES_PER_REQUEST}"
        )
    if not math.isfinite(start) or start < 0:
        raise ValueError("start must be a finite, non-negative second")
    stop = duration(source) if end is None else end
    if not math.isfinite(stop):
        raise ValueError("end must be a finite second")
    if stop <= start:
        raise ValueError("end must be later than start")
    if end is not None and stop > duration(source):
        raise ValueError("end must not be later than the clip's duration")

    span = stop - start
    timestamps = [
        start + span * (index + 0.5) / frame_count
        for index in range(frame_count)
    ]
    # A unique mode-0700 directory keeps every temporary frame inside the project.
    with tempfile.TemporaryDirectory(
        prefix=".mcp-video-", dir=project_directory()
    ) as temporary:
        frames = []
        for index, timestamp in enumerate(timestamps, start=1):
            frame = Path(temporary) / f"frame-{index:04d}.png"
            extract_frame(source, timestamp, frame)
            frames.append(frame)

        frame_index = "\n".join(
            f"Frame {index}: {timestamp:.3f} seconds."
            for index, timestamp in enumerate(timestamps, start=1)
        )
        prompt = (
            f"These frames were sampled from {source.name}, in this order:\n"
            f"{frame_index}\n\n"
            "They are discrete samples, not continuous footage. Infer motion "
            "only where the frames support it, and say when sampling leaves "
            f"the answer uncertain.\n\nQuestion: {question}"
        )
        return ask(frames, prompt)


if __name__ == "__main__":
    mcp.run()
