"""Timestamped, speaker-marked transcription through the fleet's AI gateway."""

import os
from pathlib import Path
from typing import Literal

import httpx
from mcp.server import MCPServer

BASE_URL = os.environ["TRANSCRIBE_BASE_URL"]
ROUTES = {
    "multilingual": os.environ["TRANSCRIBE_MODEL_MULTILINGUAL"],
    "russian": os.environ["TRANSCRIBE_MODEL_RUSSIAN"],
}
UNKNOWN = "UNKNOWN"

mcp = MCPServer("transcribe-recordings")


def gateway_token() -> str:
    token_file = os.environ.get("GATEWAY_TOKEN_FILE")
    if not token_file:
        raise RuntimeError(
            "GATEWAY_TOKEN_FILE must name the file containing the caller's "
            "bare AI-gateway token"
        )
    token = Path(token_file).read_bytes().rstrip(b"\r\n")
    if not token or b"\n" in token or b"\r" in token:
        raise RuntimeError(
            "GATEWAY_TOKEN_FILE must contain one non-empty bearer-token line"
        )
    return token.decode("utf-8")


def clock(seconds: float) -> str:
    whole = int(seconds)
    return f"{whole // 3600:02d}:{whole // 60 % 60:02d}:{whole % 60:02d}"


@mcp.tool()
def transcribe(
    path: str,
    route: Literal["russian", "multilingual"] = "russian",
    language: str | None = None,
) -> str:
    """Transcribe a recording into timestamped text marked by speaker.

    The transcription backend owns the concrete speech and diarisation models.
    Speaker labels distinguish voices; they do not identify people by name.
    The portable input set consists of audio containers, not video containers.

    Args:
        path: The recording, relative to the current directory or absolute.
        route: Use russian for Russian or English speech, or multilingual for
            another language.
        language: An optional ISO-639-1 language code for the multilingual
            route, such as en. If omitted, the backend applies its configured
            language default.
    """
    source = Path(path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"No such file: {source}")
    if language is not None and route != "multilingual":
        raise ValueError("language is available only with the multilingual route")

    # Speaker marking is opt-in, and a backend may still omit a segment's label.
    form = {
        "diarize": "true",
        "model": ROUTES[route],
        "response_format": "verbose_json",
    }
    if language is not None:
        form["language"] = language

    with source.open("rb") as audio, httpx.Client(
        base_url=BASE_URL,
        headers={"Authorization": f"Bearer {gateway_token()}"},
        # Model loading and diarisation may take as long as the gateway permits an answer.
        timeout=3600,
    ) as client:
        response = client.post(
            "audio/transcriptions",
            data=form,
            files={"file": (source.name, audio)},
        )
    if response.status_code != 200:
        raise RuntimeError(
            f"Transcription failed ({response.status_code}): {response.text}"
        )

    result = response.json()
    segments = result["segments"]
    labels = sorted({segment.get("speaker") or UNKNOWN for segment in segments})
    speakers = ", ".join(labels) if labels else "none detected"
    lines = [
        f"# Transcript: {source.name}",
        f"Duration {clock(result['duration'])}; speakers: {speakers}.",
    ]
    lines.extend(
        f"**{segment.get('speaker') or UNKNOWN}** "
        f"[{clock(segment['start'])}–{clock(segment['end'])}] {segment['text']}"
        for segment in segments
    )
    return "\n\n".join(lines) + "\n"


if __name__ == "__main__":
    mcp.run()
