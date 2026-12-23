import base64
import math
import mimetypes
import os
import subprocess
from pathlib import Path

import httpx
from mcp.server import MCPServer

# The picture-only model receives a bounded set of representative frames from each clip.
CLIP_FRAME_COUNT = 8
FFMPEG = os.environ["FFMPEG"]
FFPROBE = os.environ["FFPROBE"]
LOOK_BASE_URL = os.environ["VISION_LOOK_BASE_URL"]
LOOK_MODEL = os.environ["VISION_LOOK_MODEL"]
# A gateway answer may legitimately stream for an hour.
REQUEST_TIMEOUT = 3600

mcp = MCPServer("look-at-pictures")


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


def source_path(path: str) -> Path:
    source = Path(path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"No such file: {source}")
    return source


def data_part(data: bytes, mime: str) -> dict:
    encoded = base64.b64encode(data).decode("ascii")
    return {
        "type": "image_url",
        "image_url": {"url": f"data:{mime};base64,{encoded}"},
    }


def text_part(text: str) -> dict:
    return {"type": "text", "text": text}


def decode(command: list[str], source: Path) -> bytes:
    try:
        result = subprocess.run(command, check=True, capture_output=True)
    except subprocess.CalledProcessError as error:
        detail = error.stderr.decode("utf-8", errors="replace").strip()
        raise ValueError(
            f"Could not decode {source}: {detail or 'the decoder failed'}"
        ) from error
    return result.stdout


def clip_duration(source: Path) -> float:
    output = decode(
        [
            FFPROBE,
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=noprint_wrappers=1:nokey=1",
            str(source),
        ],
        source,
    )
    try:
        duration = float(output.decode("ascii").strip())
    except (UnicodeDecodeError, ValueError) as error:
        raise ValueError(f"Could not determine the duration of {source}") from error
    if not math.isfinite(duration) or duration <= 0:
        raise ValueError(f"Clip has no usable duration: {source}")
    return duration


def clip_frame(source: Path, timestamp: float) -> dict:
    frame = decode(
        [
            FFMPEG,
            "-nostdin",
            "-v",
            "error",
            "-ss",
            f"{timestamp:.6f}",
            "-i",
            str(source),
            "-map",
            "0:v:0",
            "-frames:v",
            "1",
            "-f",
            "image2pipe",
            "-c:v",
            "png",
            "pipe:1",
        ],
        source,
    )
    if not frame:
        raise ValueError(f"Could not extract a frame from {source}")
    return data_part(frame, "image/png")


def input_parts(path: str, index: int) -> list[dict]:
    source = source_path(path)
    mime = mimetypes.guess_type(source.name)[0]
    if mime is not None and mime.startswith("image/"):
        return [
            text_part(f"Input {index} is a picture."),
            data_part(source.read_bytes(), mime),
        ]
    if mime is None or not mime.startswith("video/"):
        raise ValueError(f"{source} is not a recognized picture or video clip")

    duration = clip_duration(source)
    parts = []
    for frame_index in range(CLIP_FRAME_COUNT):
        timestamp = duration * (frame_index + 0.5) / CLIP_FRAME_COUNT
        parts.append(
            text_part(
                f"Input {index}, clip frame {frame_index + 1} "
                f"at {timestamp:.2f} seconds."
            )
        )
        parts.append(clip_frame(source, timestamp))
    return parts


def ask(content: list[dict]) -> str:
    with httpx.Client(base_url=LOOK_BASE_URL, timeout=REQUEST_TIMEOUT) as client:
        response = client.post(
            "/chat/completions",
            headers={"Authorization": f"Bearer {gateway_token()}"},
            json={
                "model": LOOK_MODEL,
                "messages": [{"role": "user", "content": content}],
            },
        )
    response.raise_for_status()
    answer = response.json()["choices"][0]["message"]["content"]
    if not isinstance(answer, str):
        raise RuntimeError("The model returned no text answer")
    return answer.strip()


@mcp.tool()
def look(paths: list[str], question: str) -> str:
    """Answer one question about one or many local pictures or video clips.

    Use the main model to find which screenshots show an error, explain a
    diagram or chart, diagnose a layout, compare screenshots, or inspect a
    clip. It also reads printed or handwritten Russian or English text in
    scans, screenshots and photos; ask for word-for-word transcription when
    needed. Clips are decoded locally and represented by ordered frame samples.

    For many inputs, use the answer to find the few that matter, then open
    those yourself when the answer decides something. Always open the picture
    yourself for the last check before calling work done, when a wrong answer
    would be costly, or for questions of taste such as design, spacing, colour
    or readability. Also look yourself when this answer is vague, contradicts
    other evidence, or does not fit the code being checked. The answer is a
    lead to check, not an independent verification.

    Args:
        paths: Pictures or clips, relative to the current directory or
            absolute. Use a one-element list for a single input. Inputs are
            numbered in this order so the answer can identify them.
        question: The same question to answer about every input.
    """
    if not paths:
        raise ValueError("look needs at least one picture or clip")
    if not question.strip():
        raise ValueError("The question must not be empty")

    content = []
    for index, path in enumerate(paths, start=1):
        content.extend(input_parts(path, index))
    content.append(
        text_part(
            "Answer the following question about every input above. Refer to "
            "input numbers where that makes the answer clearer. Clip frames "
            "are ordered samples, so do not claim to have observed events "
            "between them.\n\n"
            f"Question: {question}"
        )
    )
    return ask(content)


if __name__ == "__main__":
    mcp.run()
