"""Serve local speech recognition and diarization through OpenAI's transcription API."""

import argparse
import bisect
import os
import shutil
import subprocess
import tempfile
import threading
import wave
from dataclasses import dataclass
from pathlib import Path

import uvicorn
from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import PlainTextResponse

SAMPLE_RATE = 16000
MAX_GAP = 1.0
MAX_UTTERANCE = 30.0
NEAREST_TURN_LIMIT = 2.0
UNKNOWN = "UNKNOWN"

app = FastAPI(docs_url=None, openapi_url=None, redoc_url=None)
gpu = threading.Lock()
runtime = None


@dataclass
class Word:
    text: str
    start: float
    end: float
    speaker: str = UNKNOWN


@dataclass
class Runtime:
    route: str
    model_id: str
    recognizer: object
    diarizer: object


def load_runtime(route: str, model_id: str) -> Runtime:
    """Load only local artifacts; model population is a separate service's job."""
    import faster_whisper
    import gigaam
    import gigaam.vad_utils
    import torch
    from pyannote.audio import Pipeline

    segmentation = os.environ["TRANSCRIPTION_SEGMENTATION"]
    # GigaAM otherwise asks the Hub cache for this path, while model-files publishes plain directories.
    gigaam.vad_utils.resolve_local_segmentation_path = lambda _model_id: segmentation

    if route == "russian":
        recognizer = gigaam.load_model(
            "v3_e2e_rnnt",
            device="cuda",
            download_root=os.environ["TRANSCRIPTION_GIGAAM"],
        )
    else:
        recognizer = faster_whisper.WhisperModel(
            os.environ["TRANSCRIPTION_WHISPER"],
            device="cuda",
            compute_type="float16",
        )

    diarizer = Pipeline.from_pretrained(
        os.environ["TRANSCRIPTION_DIARIZATION"]
    ).to(torch.device("cuda"))
    return Runtime(route, model_id, recognizer, diarizer)


def diarize_turns(wav: Path, speakers: dict[str, int | None]):
    supplied = {name: value for name, value in speakers.items() if value is not None}
    output = runtime.diarizer(str(wav), **supplied)
    return sorted(
        (segment.start, segment.end, str(label))
        for segment, _, label in output.exclusive_speaker_diarization.itertracks(
            yield_label=True
        )
    )


def gigaam_words(wav: Path) -> list[Word]:
    result = runtime.recognizer.transcribe_longform(
        str(wav),
        word_timestamps=True,
        # tuned: CMP 90HX — batch 32 is the established long-form inference setting.
        fr_batch_size=32,
        max_duration=22.0,
        min_duration=15.0,
    )
    return sorted(
        (
            Word(word.text.strip(), word.start, word.end)
            for segment in result.segments
            for word in segment.words or []
            if word.text.strip()
        ),
        key=lambda word: (word.start, word.end),
    )


def whisper_words(wav: Path, language: str | None):
    segments, info = runtime.recognizer.transcribe(
        str(wav),
        language=language,
        word_timestamps=True,
        vad_filter=True,
    )
    words = sorted(
        (
            Word(word.word.strip(), word.start, word.end)
            for segment in segments
            for word in segment.words or []
            if word.word.strip()
        ),
        key=lambda word: (word.start, word.end),
    )
    return words, info.language


def assign_speakers(words: list[Word], turns: list[tuple[float, float, str]]) -> None:
    """Use total overlap, then the nearest turn where recognition and VAD disagree."""
    if not turns:
        return

    starts = [turn[0] for turn in turns]
    for word in words:
        overlap = {}
        gaps = []
        candidates = turns[: bisect.bisect_right(starts, word.end + NEAREST_TURN_LIMIT)]
        for start, end, speaker in candidates:
            if end < word.start - NEAREST_TURN_LIMIT:
                continue
            shared = min(word.end, end) - max(word.start, start)
            if shared > 0:
                overlap[speaker] = overlap.get(speaker, 0.0) + shared
                continue

            if end <= word.start:
                gap = word.start - end
            else:
                gap = start - word.end
            if 0 <= gap <= NEAREST_TURN_LIMIT:
                gaps.append((gap, speaker))

        if overlap:
            word.speaker = max(overlap, key=overlap.get)
        elif gaps:
            word.speaker = min(gaps)[1]


def utterances(words: list[Word]) -> list[list[Word]]:
    grouped = []
    for word in words:
        if (
            grouped
            and word.speaker == grouped[-1][0].speaker
            and word.start - grouped[-1][-1].end <= MAX_GAP
            and word.end - grouped[-1][0].start <= MAX_UTTERANCE
        ):
            grouped[-1].append(word)
        else:
            grouped.append([word])
    return grouped


def make_segments(words: list[Word]) -> list[dict]:
    return [
        {
            "start": round(group[0].start, 3),
            "end": round(group[-1].end, 3),
            "speaker": group[0].speaker,
            "text": " ".join(word.text for word in group),
        }
        for group in utterances(words)
    ]


def srt_time(seconds: float) -> str:
    milliseconds = round(seconds * 1000)
    hours, milliseconds = divmod(milliseconds, 3_600_000)
    minutes, milliseconds = divmod(milliseconds, 60_000)
    secs, milliseconds = divmod(milliseconds, 1000)
    return f"{hours:02}:{minutes:02}:{secs:02},{milliseconds:03}"


def as_srt(segments: list[dict]) -> str:
    return "\n\n".join(
        f"{index}\n{srt_time(segment['start'])} --> {srt_time(segment['end'])}\n"
        f"[{segment['speaker']}] {segment['text']}"
        for index, segment in enumerate(segments, start=1)
    )


def decode_audio(source: Path, wav: Path) -> None:
    try:
        subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-v",
                "error",
                "-i",
                str(source),
                "-vn",
                "-ac",
                "1",
                "-ar",
                str(SAMPLE_RATE),
                "-c:a",
                "pcm_s16le",
                str(wav),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
    except subprocess.CalledProcessError as error:
        detail = error.stderr.strip() or str(error)
        raise HTTPException(400, f"could not decode the audio: {detail}") from error


def respond(
    response_format: str,
    segments: list[dict],
    language: str,
    duration: float,
):
    text = " ".join(segment["text"] for segment in segments)
    if response_format == "text":
        return PlainTextResponse(text)
    if response_format == "srt":
        return PlainTextResponse(as_srt(segments))
    if response_format == "json":
        return {"text": text}
    return {
        "task": "transcribe",
        "language": language,
        "duration": duration,
        "text": text,
        "speakers": sorted({segment["speaker"] for segment in segments}),
        "segments": [
            {"id": index, **segment} for index, segment in enumerate(segments)
        ],
    }


@app.get("/health")
def health() -> dict:
    return {}


@app.post("/audio/transcriptions")
@app.post("/v1/audio/transcriptions")
def audio_transcriptions(
    file: UploadFile = File(...),
    model: str = Form(...),
    response_format: str = Form("verbose_json"),
    language: str | None = Form(None),
    diarize: bool = Form(True),
    num_speakers: int | None = Form(None),
    min_speakers: int | None = Form(None),
    max_speakers: int | None = Form(None),
):
    if model != runtime.model_id:
        raise HTTPException(400, f"this process serves model {runtime.model_id}")
    if response_format not in {"text", "srt", "json", "verbose_json"}:
        raise HTTPException(400, f"unsupported response_format {response_format}")
    if language is not None and runtime.route != "multilingual":
        raise HTTPException(400, "the language parameter belongs to the multilingual model")

    with gpu, tempfile.TemporaryDirectory(prefix="transcription-") as temporary:
        source = Path(temporary) / "upload"
        wav = Path(temporary) / "audio.wav"
        with source.open("wb") as destination:
            shutil.copyfileobj(file.file, destination)
        decode_audio(source, wav)

        with wave.open(str(wav)) as stream:
            duration = stream.getnframes() / SAMPLE_RATE

        turns = (
            diarize_turns(
                wav,
                {
                    "num_speakers": num_speakers,
                    "min_speakers": min_speakers,
                    "max_speakers": max_speakers,
                },
            )
            if diarize
            else []
        )

        if runtime.route == "multilingual":
            words, detected = whisper_words(wav, language)
        else:
            words, detected = gigaam_words(wav), "russian"

        assign_speakers(words, turns)
        segments = make_segments(words)
        return respond(response_format, segments, detected, duration)


def main() -> None:
    global runtime

    parser = argparse.ArgumentParser()
    parser.add_argument("--route", choices=["multilingual", "russian"], required=True)
    parser.add_argument("--model-id", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, required=True)
    arguments = parser.parse_args()

    runtime = load_runtime(arguments.route, arguments.model_id)
    uvicorn.run(app, host=arguments.host, port=arguments.port, access_log=False)


if __name__ == "__main__":
    main()
