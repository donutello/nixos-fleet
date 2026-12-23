#!/usr/bin/env python3
"""Check one answer and measure whether a cold long prompt stalls steady decoding.

The host-side ``report`` command waits for the server, checks one answer, runs the
concurrency test, writes its events and summary, and prints that summary as one
JSON object. It exits nonzero on a failed answer, a timed-out cold prompt,
request errors, or a ten-second window in which no steady request makes progress.

``stall`` runs the concurrency test without the answer check. ``check`` performs
only the answer check, and ``calibrate`` measures the corpus's characters/token
ratio. --model is required. The URL defaults to the host's loopback server; a
remote gateway can instead be selected with --url and --token-file or
BENCH_TOKEN.
"""

import argparse
import glob
import http.client
import json
import os
import random
import re
import ssl
import string
import sys
import threading
import time
import urllib.parse
from pathlib import Path

CHARS_PER_TOKEN = float(os.environ.get("BENCH_CHARS_PER_TOKEN", "3.83"))
HTTP_TIMEOUT_SECONDS = 3600


class Endpoint:
    def __init__(self, url, model, token):
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname:
            raise ValueError("the benchmark URL must be an HTTP(S) URL")
        self.scheme = parsed.scheme
        self.host = parsed.hostname
        self.port = parsed.port or (443 if parsed.scheme == "https" else 80)
        self.base_path = parsed.path.rstrip("/")
        self.model = model
        self.token = token

    def connection(self):
        if self.scheme == "https":
            return http.client.HTTPSConnection(
                self.host,
                self.port,
                timeout=HTTP_TIMEOUT_SECONDS,
                context=ssl.create_default_context(),
            )
        return http.client.HTTPConnection(
            self.host, self.port, timeout=HTTP_TIMEOUT_SECONDS
        )


def read_token(path):
    if path is not None:
        value = path.read_text(encoding="utf-8").strip()
        if not value or "\n" in value or "\r" in value:
            raise ValueError("the token file must contain one non-empty line")
        return value
    return os.environ.get("BENCH_TOKEN") or None


def stream_events(endpoint, path, payload, stop_event=None):
    connection = endpoint.connection()
    try:
        headers = {"Content-Type": "application/json"}
        if endpoint.token:
            headers["Authorization"] = f"Bearer {endpoint.token}"
        connection.request(
            "POST",
            endpoint.base_path + path,
            body=json.dumps(payload),
            headers=headers,
        )
        response = connection.getresponse()
        if response.status != 200:
            raise RuntimeError(f"HTTP {response.status}: {response.read()[:500]!r}")
        for raw_line in response:
            if stop_event is not None and stop_event.is_set():
                return
            line = raw_line.strip()
            if not line.startswith(b"data: ") or line == b"data: [DONE]":
                continue
            yield json.loads(line[6:])
    finally:
        connection.close()


def completion(endpoint, prompt, max_tokens, on_tokens, stop_event=None):
    payload = {
        "model": endpoint.model,
        "prompt": prompt,
        "max_tokens": max_tokens,
        "temperature": 0.6,
        "ignore_eos": True,
        "stream": True,
        "stream_options": {
            "include_usage": True,
            "continuous_usage_stats": True,
        },
    }
    started = time.monotonic()
    first_token = None
    usage = None
    for event in stream_events(
        endpoint, "/completions", payload, stop_event=stop_event
    ):
        if not event.get("usage"):
            continue
        usage = event["usage"]
        count = usage.get("completion_tokens")
        if count:
            now = time.monotonic()
            if first_token is None:
                first_token = now
            on_tokens(now, count)
    return first_token, time.monotonic() - started, usage


def chat(endpoint, content, max_tokens):
    payload = {
        "model": endpoint.model,
        "messages": [{"role": "user", "content": content}],
        "max_tokens": max_tokens,
        "temperature": 0,
        "ignore_eos": True,
        "stream": True,
        "stream_options": {"include_usage": True},
        "chat_template_kwargs": {"enable_thinking": False},
    }
    started = time.monotonic()
    first_token = None
    usage = None
    pieces = []
    for event in stream_events(endpoint, "/chat/completions", payload):
        if event.get("usage"):
            usage = event["usage"]
        for choice in event.get("choices", []):
            delta = choice.get("delta", {})
            text = delta.get("content") or ""
            reasoning = (
                delta.get("reasoning_content") or delta.get("reasoning") or ""
            )
            if first_token is None and (text or reasoning):
                first_token = time.monotonic()
            if text:
                pieces.append(text)
    ended = time.monotonic()
    if usage is None:
        raise RuntimeError("the response contained no usage record")
    return {
        "answer": "".join(pieces),
        "completion_tokens": usage["completion_tokens"],
        "prompt_tokens": usage["prompt_tokens"],
        "seconds": ended - started,
        "ttft": (first_token or ended) - started,
    }


def wait_for_answer(endpoint, timeout):
    deadline = time.monotonic() + timeout
    last_error = None
    while True:
        try:
            result = chat(endpoint, "Reply with the single word: ready.", 64)
            if not result["answer"].strip():
                raise RuntimeError("the server returned an empty answer")
            return {
                "answer": result["answer"].strip(),
                "completion_tokens": result["completion_tokens"],
                "seconds": round(result["seconds"], 3),
                "ttft": round(result["ttft"], 3),
            }
        except (OSError, RuntimeError, ValueError) as error:
            last_error = str(error)
            if time.monotonic() >= deadline:
                raise RuntimeError(f"the answer check did not pass: {last_error}")
            time.sleep(min(2.0, max(0.0, deadline - time.monotonic())))


def corpus_text(root):
    if root is None:
        raise ValueError("a Nix corpus directory is required; set --corpus")
    files = sorted(glob.glob(os.path.join(root, "**", "*.nix"), recursive=True))
    if not files:
        raise ValueError(f"no Nix files found under {root}")
    parts = []
    for name in files:
        with open(name, errors="replace") as stream:
            relative = os.path.relpath(name, root)
            parts.append(f"# file: {relative}\n{stream.read()}\n")
    return "".join(parts)


def nonce():
    return "".join(random.choice(string.ascii_lowercase) for _ in range(24))


def calibrate(endpoint, text):
    sample = text[:60000]
    _, total, usage = completion(endpoint, sample, 1, lambda *_: None)
    if usage is None or not usage.get("prompt_tokens"):
        raise RuntimeError("calibration returned no prompt-token count")
    return {
        "chars_per_token": len(sample) / usage["prompt_tokens"],
        "prompt_tokens": usage["prompt_tokens"],
        "seconds": round(total, 3),
    }


def rate(series_list, start, end):
    if end <= start:
        return 0.0
    total = 0
    for series in series_list:
        points = [(at, count) for at, count in series if start <= at <= end]
        before = [count for at, count in series if at < start]
        if points:
            total += points[-1][1] - (before[-1] if before else points[0][1])
    return total / (end - start)


def worst_window(series_list, start, end, width=10.0):
    if end - start < width:
        return rate(series_list, start, end)
    starts = [start + offset for offset in range(int(end - start - width) + 1)]
    return min(rate(series_list, begin, begin + width) for begin in starts)


def run_stall(endpoint, text, args, results_dir):
    if args.steady < 1 or args.cold < 1:
        raise ValueError("at least one steady and one cold request are required")

    def slice_tokens(offset_tokens, token_count):
        start = int(offset_tokens * CHARS_PER_TOKEN)
        result = text[start : start + int(token_count * CHARS_PER_TOKEN)]
        if not result:
            raise ValueError("the requested context slice is beyond the corpus")
        return result

    steady_prompts = [
        f"# steady session {index}\n"
        + slice_tokens(index * args.steady_ctx, args.steady_ctx)
        for index in range(args.steady)
    ]
    cold_offset = args.steady * args.steady_ctx
    events = {
        "cold_errors": [],
        "requests": [],
        "steady": [[] for _ in range(args.steady)],
    }
    started = time.monotonic()

    for index, prompt in enumerate(steady_prompts):
        _, total, usage = completion(endpoint, prompt, 1, lambda *_: None)
        if usage is None:
            raise RuntimeError(f"warm-up {index} returned no usage record")
        events["requests"].append(
            {
                "kind": "warm",
                "seconds": total,
                "session": index,
                "usage": usage,
            }
        )
        print(
            f"warm {index}: {total:.1f}s, {usage['prompt_tokens']} prompt tokens",
            file=sys.stderr,
            flush=True,
        )

    stop_steady = threading.Event()

    def steady(index):
        base = 0
        while not stop_steady.is_set():
            series = events["steady"][index]

            def on_tokens(at, count, base=base):
                series.append((at, base + count))

            try:
                first_token, total, usage = completion(
                    endpoint,
                    steady_prompts[index],
                    args.max_tokens,
                    on_tokens,
                    stop_steady,
                )
            except Exception as error:
                if not stop_steady.is_set():
                    events["requests"].append(
                        {
                            "at": time.monotonic(),
                            "error": str(error),
                            "kind": "steady-error",
                            "session": index,
                        }
                    )
                    time.sleep(1)
                continue
            if stop_steady.is_set():
                break
            events["requests"].append(
                {
                    "end": time.monotonic(),
                    "first_token": first_token,
                    "kind": "steady",
                    "seconds": total,
                    "session": index,
                    "usage": usage,
                }
            )
            if series:
                base = series[-1][1]

    steady_threads = [
        threading.Thread(target=steady, args=(index,), daemon=True)
        for index in range(args.steady)
    ]
    steady_started = time.monotonic()
    for thread in steady_threads:
        thread.start()
    time.sleep(args.pre)

    cold_results = []
    cold_stop = threading.Event()

    def cold(index):
        prompt = f"# {nonce()}\n" + slice_tokens(
            cold_offset + index * args.cold_ctx, args.cold_ctx
        )
        sent = time.monotonic()
        try:
            first_token, total, usage = completion(
                endpoint,
                prompt,
                16,
                lambda *_: None,
                cold_stop,
            )
            if usage is None:
                raise RuntimeError("the cold response contained no usage record")
            cold_results.append(
                {
                    "first_token": first_token,
                    "seconds": total,
                    "sent": sent,
                    "usage": usage,
                }
            )
        except Exception as error:
            if not cold_stop.is_set():
                events["cold_errors"].append(
                    {"error": str(error), "session": index}
                )

    cold_started = time.monotonic()
    cold_threads = [
        threading.Thread(target=cold, args=(index,), daemon=True)
        for index in range(args.cold)
    ]
    for thread in cold_threads:
        thread.start()
    deadline = cold_started + args.cold_timeout
    for thread in cold_threads:
        thread.join(timeout=max(0.0, deadline - time.monotonic()))
    cold_finished = time.monotonic()
    cold_stop.set()
    for thread in cold_threads:
        thread.join(timeout=30)

    time.sleep(args.post)
    stop_steady.set()
    for thread in steady_threads:
        thread.join(timeout=30)
    ended = time.monotonic()

    series_list = events["steady"]
    during_worst = worst_window(series_list, cold_started, cold_finished)
    before_rate = rate(series_list, steady_started + 10, cold_started)
    during_rate = rate(series_list, cold_started, cold_finished)
    after_rate = rate(series_list, cold_finished + 5, ended - 1)
    errors = [
        request
        for request in events["requests"]
        if request["kind"] == "steady-error"
    ]
    cold_results.sort(key=lambda result: result["sent"])
    timed_out = max(
        0, args.cold - len(cold_results) - len(events["cold_errors"])
    )
    failures = []
    if before_rate <= 0:
        failures.append("steady decoding made no progress before the cold prompt")
    if during_worst <= 0:
        failures.append("steady decoding stalled during the cold prompt")
    if after_rate <= 0:
        failures.append("steady decoding did not resume after the cold prompt")
    if timed_out:
        failures.append(f"{timed_out} cold prompt(s) timed out")
    if events["cold_errors"]:
        failures.append("a cold prompt failed")
    if errors:
        failures.append(f"steady requests recorded {len(errors)} error(s)")

    summary = {
        "after_tok_s": round(after_rate, 1),
        "before_tok_s": round(before_rate, 1),
        "cold_ctx": args.cold_ctx,
        "cold_prompt_tokens": [
            result["usage"]["prompt_tokens"]
            for result in cold_results
            if result["usage"]
        ],
        "cold_seconds": [
            round(result["seconds"], 1) for result in cold_results
        ],
        "cold_timed_out": timed_out,
        "cold_ttft": [
            None
            if result["first_token"] is None
            else round(result["first_token"] - result["sent"], 3)
            for result in cold_results
        ],
        "during_tok_s": round(during_rate, 1),
        "during_worst10s_tok_s": round(during_worst, 1),
        "errors": errors + events["cold_errors"],
        "failures": failures,
        "label": args.label,
        "steady": args.steady,
        "steady_ctx": args.steady_ctx,
    }
    events["cold"] = cold_results
    results_dir.mkdir(parents=True, exist_ok=True)
    destination = results_dir / f"{args.label}.json"
    with destination.open("w", encoding="utf-8") as stream:
        json.dump(
            {
                "events": events,
                "summary": summary,
                "time": {
                    "cold": cold_started,
                    "cold_done": cold_finished,
                    "end": ended,
                    "start": started,
                    "steady": steady_started,
                },
            },
            stream,
        )
    return summary


def add_stall_arguments(parser):
    parser.add_argument("--label", required=True)
    parser.add_argument("--steady", type=int, default=1)
    parser.add_argument("--steady-ctx", type=int, default=120000)
    parser.add_argument("--cold-ctx", type=int, default=170000)
    parser.add_argument("--cold", type=int, default=1)
    parser.add_argument("--pre", type=float, default=45)
    parser.add_argument("--post", type=float, default=45)
    parser.add_argument("--max-tokens", type=int, default=2000)
    parser.add_argument("--cold-timeout", type=float, default=600)


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--url",
        default=os.environ.get("BENCH_URL", "http://127.0.0.1:8012/v1"),
    )
    parser.add_argument("--model", default=os.environ.get("BENCH_MODEL"), required=True)
    parser.add_argument("--token-file", type=Path)
    parser.add_argument("--corpus", default=os.environ.get("BENCH_CORPUS"))
    parser.add_argument("--results-dir", type=Path, default=Path("results"))
    commands = parser.add_subparsers(dest="command", required=True)

    check_parser = commands.add_parser("check")
    check_parser.add_argument("--start-timeout", type=float, default=0)

    commands.add_parser("calibrate")

    stall_parser = commands.add_parser("stall")
    add_stall_arguments(stall_parser)

    report_parser = commands.add_parser("report")
    add_stall_arguments(report_parser)
    report_parser.add_argument("--start-timeout", type=float, default=3600)
    return parser


def main():
    args = build_parser().parse_args()
    label = getattr(args, "label", "check")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", label):
        raise ValueError("the label must be safe to use as a file name")
    endpoint = Endpoint(args.url, args.model, read_token(args.token_file))

    if args.command == "check":
        print(json.dumps(wait_for_answer(endpoint, args.start_timeout)))
        return 0

    text = corpus_text(args.corpus)
    if args.command == "calibrate":
        print(json.dumps(calibrate(endpoint, text)))
        return 0

    answer = None
    if args.command == "report":
        answer = wait_for_answer(endpoint, args.start_timeout)
    summary = run_stall(endpoint, text, args, args.results_dir)
    if answer is not None:
        summary["answer_check"] = answer
    print(json.dumps(summary, sort_keys=True))
    return 1 if summary["failures"] else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (KeyError, OSError, RuntimeError, ValueError) as error:
        print(f"benchmark: {error}", file=sys.stderr)
        sys.exit(1)
