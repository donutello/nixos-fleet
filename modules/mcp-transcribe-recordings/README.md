# Transcription MCP server

The `transcribe-recordings` server turns a local audio recording into a Markdown transcript with timestamps and speaker
labels. It sends the recording through the fleet's AI gateway; the backend owns the concrete speech and
diarisation models, so callers select a language route rather than a model product. Russian and English use the
`russian` route; other languages use `multilingual`.

The server handles only explicit transcription requests. It is not a chat voice-message bot.

## Enable it and supply a credential

`transcribe-recordings` is not enabled by default. A project opts in by enabling the registry entry named `transcribe-recordings` in its
`.agents/mcp.json`; the box translates that selection into each agent's configuration. Its command is
`mcp-transcribe-recordings`.

It has no account or key of its own and uses the box owner's gateway token, which
[every tool server gets the same way](../mcp-servers/README.md#add-a-server). A missing or invalid token file makes a tool call fail.
[The web edge README](../nginx-edge/README.md#issue-rotate-or-revoke-a-personal-token) issues, rotates and revokes tokens.

## Transcribe a recording

Call the `transcribe` tool with these arguments:

| Argument | Meaning |
|---|---|
| `path` | Required recording path, absolute or relative to the current directory. `~` is expanded here. The path must resolve to an existing file. |
| `route` | `russian` by default, for Russian or English. Use `multilingual` for another language. |
| `language` | Optional on the `multilingual` route only: an ISO-639-1 language code, such as `en`. |

Omitting `language` leaves language selection to the backend's configured default. Passing it with the `russian`
route is an error. The tool performs no language-code validation of its own; an unsupported value is a backend
error.

The portable input set is the C++ backend's natively decoded audio: WAV, FLAC, MP3, OGG Vorbis, AIFF, W64, RF64,
Opus, raw ADTS AAC-LC, M4A, ALAC, CAF, and WebM containing Opus or Vorbis. It resamples the selected audio to mono
at 16 kHz. Video containers, WMA, AMR and raw PCM are not in that set; convert them first, for example to mono
16-bit WAV at 16 kHz. Undecodable input fails the call.

For WebM or Matroska with several audio tracks, the native loader takes the first Opus or Vorbis audio track. The
other native decoders handle one stream. Convert material whose stream selection matters rather than relying on an
unspecified choice.

The C++ server rejects an upload body over 512 MB with HTTP 413. It documents no separate recording-duration
ceiling and divides long recordings into chunks for processing. Model loading, diarisation and transcription must
nevertheless finish within the one-hour gateway and client timeout, so an arbitrarily long recording is not
guaranteed to complete.

## Transcript output

Every call explicitly requests diarisation and `verbose_json`. Speaker labels distinguish voices; they do not
identify people by name. Diarisation assigns at most one speaker to a segment. Its label resolution cannot be finer
than the recogniser's segment grid: a segment crossing a speaker change can be assigned to the speaker occupying
most of it. Where word timestamps are available, the diariser can split segments at speaker-turn boundaries.

Speaker labels on a long, internally chunked recording can be chunk-local. The same letter in different chunks is
not proof that the same person spoke, and different letters need not indicate different people.

A segment without a speaker label is displayed as `UNKNOWN`. The top-level response has no portable speaker list,
so the tool derives its summary from the returned segments.

The tool returns Markdown containing:

- a heading with the recording's filename;
- the decoded audio duration, including silence, and the sorted speaker labels that occur in the transcript;
- chronological segments, each with its speaker, start and end times, and text.

Times are displayed as `HH:MM:SS`, without sub-second precision. Recognition supplies the segment boundaries; long
audio is normally bounded into chunks of at most 30 seconds before diarisation labels the result. A decodable
recording containing no detected speech succeeds with its decoded duration, empty text, `none detected` in the
summary and no segments.

## State, backup and recovery

This MCP server keeps no accounts, database, job history, transcript store or other service state. It returns the
transcript to the caller and does not write a transcript file itself. A transcript that a caller saves remains
ordinary project data, not service state; preserve it with that project if it is needed. The module has nothing of
its own to back up or restore.

Restore a lost installation by deploying the configuration and providing the caller-owned token file again. The
backend's environment, replaceable model files and model recovery procedures are documented in the
[transcription README](../speech-to-text/README.md).
