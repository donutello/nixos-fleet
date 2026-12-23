# Transcription

This module serves speech-to-text with speaker turns through the AI gateway. The Russian route uses GigaAM v3
long-form recognition; the multilingual route uses Whisper large-v3 through faster-whisper. Both use pyannote's
community-1 exclusive diarization. GigaAM's long-form voice-activity detection uses pyannote segmentation-3.0.

This Nix-built Python service remains the implementation until the C++ replacement matches both word and speaker
accuracy on the labelled comparison recordings. Model or diarizer changes are measurements first, not substitutions
at start-up.

## Requests

The public route is `POST /v1/audio/transcriptions` on the host's AI gateway. Use the model IDs from
`fleet.inference.helpers.speechToText`; no model name is fixed by this module. Gateway bearer authentication and
streaming timeouts apply as usual. nginx sends transcriptions directly to llama-swap so speaker controls and the
response's speaker fields survive unchanged.

The multipart request accepts:

| Field | Meaning |
|---|---|
| `file` | Any audio or video container ffmpeg can decode; only its sound is used |
| `model` | Either configured speech model ID |
| `response_format` | `verbose_json` by default, or `json`, `text`, `srt` |
| `language` | Optional Whisper language; invalid on the Russian route |
| `diarize` | Defaults to true; false leaves every speaker as `UNKNOWN` |
| `num_speakers` | Optional exact speaker count |
| `min_speakers`, `max_speakers` | Optional speaker-count bounds |

`verbose_json` returns `task`, `language`, `duration`, `text`, `speakers` and timestamped `segments`. Every segment
has `id`, `start`, `end`, `speaker` and `text`. Words are assigned to the speaker with the greatest total overlap;
a word in a gap uses a sufficiently near turn. Empty or silent recordings return empty text and segments. If no
speakers are detected, the segments remain present with speaker `UNKNOWN`.

llama-swap loads a route when requested and unloads it after the idle interval. Its model processes hold the shared
compute-card lock. An exclusive CUDA job unloads the on-demand models before taking the card; see
[the lock's README](../gpu-job-lock/README.md). The resident search model is not part of transcription and is never
unloaded for it.

## Model population and updates

The Whisper and pyannote artifacts are immutable full-revision Hub downloads managed by
[model-files](../model-files/README.md). Both pyannote repositories are gated; that README covers the read-only
token, accepting repository terms, issuing, rotating and revoking credentials. A token is needed only to fetch a
missing gated artifact, never to serve an existing one.

GigaAM's loader instead reads two files from its own checkpoint endpoint. `transcription-model-files.service`
fetches missing files, retains the checkpoint's upstream integrity check and publishes each file atomically under
`homelab.transcription.directory`. Existing files need no network access. Populate all speech artifacts directly
with:

```console
sudo prefetch-model-files
sudo prefetch-transcription-files
```

To update a Hub model, review the history named by its `pinned:` comment, replace the full commit revision and run
the repository checks. For GigaAM, review the loader source revision and any checkpoint filename or integrity-hash
change together. Deploy and successfully prefetch before restarting llama-swap:

```console
sudo systemctl restart llama-swap.service
sudo journalctl -u llama-swap.service
```

Then exercise both routes, including diarization and a request with a known speaker count. Publication alone does
not restart a running model.

## Offline behaviour and failure inspection

Model servers receive local directories, Hub and tokenizer downloads are disabled, and llama-swap is restricted to
loopback communication. Starting an already-populated configuration needs no outside service. A missing artifact or
a new revision fails its prefetch rather than starting a server with substituted content.

Inspect the population and serving stages separately:

```console
sudo systemctl status model-files-prefetch.target transcription-model-files.service
sudo journalctl -u transcription-model-files.service
sudo journalctl -u llama-swap.service
sudo systemctl status gpu-lock-control.service
```

Decode failures are client errors. Recognition and diarization failures remain server errors and appear in the
journal. Request bodies, transcripts and backend verbose request logging are not enabled.

## State and restoration

There are no transcription accounts, databases or service-owned output files. Gateway credentials belong to the
gateway module, and the Hub token is used only by artifact prefetching.

Model files, downloaded checkpoints and runtime locks are not backed up. Restore the host configuration and the
`transcribe-hf` agenix secret, then run both prefetch commands above. Confirm that every model-files `current` link
resolves and that the GigaAM checkpoint passes its integrity check before restarting llama-swap and testing both
routes. If an upstream no longer serves a required revision and no local copy survives, backups cannot reconstruct
that model.
