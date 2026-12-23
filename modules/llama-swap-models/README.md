# Helper models

This module runs the shared compute card's search and image models behind llama-swap and the AI gateway. Model IDs come
from `fleet.inference.helpers`; the transcription module registers the speech IDs separately. Importing this module
also brings in the gateway, artifact prefetching and the cooperative card lock.

## Model lifecycle

The embedding model is preloaded and resident. It does not participate in swapping and is never unloaded for an image,
speech or CUDA job. Its server has a single request slot and reads a local GGUF file.

The image and speech models form one on-demand group: starting one replaces another member of that group, while the
resident embedding model stays loaded. Idle on-demand models are unloaded. An exclusive CUDA job asks for those models
to be unloaded before taking the card; see [the lock's README](../gpu-job-lock/README.md) for job execution and cleanup.

All model commands use llama-swap's `gpu` macro and its assigned loopback port. Do not bypass that macro when adding or
changing a model command, and do not give the front-end process itself a card lock.

## Retrieval requests

EmbeddingGemma 2 uses task prefixes for queries and title/text formatting for documents. The prefixes apply to text
inputs. Use the form appropriate to the retrieval job:

| Job | Query input | Document input |
|---|---|---|
| Web or document search | `task: search result \| query: {query}` | `title: {title} \| text: {content}` |
| Question answering | `task: question answering \| query: {question}` | `title: {title} \| text: {passage}` |
| Fact checking | `task: fact checking \| query: {claim}` | `title: {title} \| text: {evidence}` |
| Code search | `task: code retrieval \| query: {query}` | `title: {title or filename} \| text: {code}` |

Use `title: none` when a document has no real title. Callers use the OpenAI-compatible `/v1/embeddings` endpoint, not
llama.cpp's native embedding endpoint.

The text-only GGUF is deliberate: the resident service does not load the model's vision or audio projection towers.

## Image requests

Generation uses `POST /v1/images/generations`; editing with an inline reference uses the multipart
`POST /v1/images/edits` endpoint with the reference in `image[]`. Both accept the same public image model ID. Generation
goes through LiteLLM, while nginx sends edits directly to llama-swap so the multipart request and its fields survive
unchanged. Gateway bearer authentication still applies to both routes.

The server command carries the full-model sampling defaults: the full step count, Euler sampling and the recommended
guidance. The Turbo sigma schedule is not installed. Image dimensions must be divisible by 32; the flow schedule is
selected automatically from the dimensions.

Upstream permits a request to override server sampling defaults, including through embedded extra arguments. Callers
that want the fleet's quality policy must omit step, sampler, guidance and sigma overrides. The service cannot freeze
those fields at the HTTP boundary.

Results are returned in the response. This module configures no persistent output gallery, upload store or generated-file
backup.

The Qwen-Image 2.1 weights are under Qwen's research licence: research or evaluation use only, with no commercial use.
A fleet importing this module must accept that restriction. The earlier Apache-licensed Qwen-Image release does not
change the licence of these weights.

## Offline behaviour and logs

Every model component is an immutable artifact fetched by `model-files` before llama-swap starts. The servers receive
local paths, Hub access and tokenizer downloads are disabled, and the unit can communicate only over loopback. Starting
or using an already-fetched revision requires no outside service.

A new or missing revision still needs its declared source. If its prefetch fails, llama-swap does not start against a
partial or silently substituted model. Artifact verification, mirrors, retries and gated-download credentials are
covered in [the model-files README](../model-files/README.md).

The journal contains llama-swap's proxy events and the model processes' operational output. Request-body HTTP logging
and backend verbose modes stay off: they are not needed for operations and can expose prompts, transcribed text or image
metadata. Inspect failures with:

```console
sudo journalctl -u llama-swap.service
sudo systemctl status model-files-prefetch.target llama-swap.service
```

## Updating models

1. Review the upstream history named by the artifact's `pinned:` comment and replace its full commit revision. If a
   quantization or filename changes, update both the artifact's `files` list and the corresponding model command.
2. Run the repository checks and deploy the change.
3. Populate changed artifacts, if the deploy has not already done so:

   ```console
   sudo prefetch-model-files
   ```

4. Restart llama-swap after the prefetch succeeds, then exercise one embedding request and both an image generation
   and an edit with an inline reference. Check the journal for fetch attempts, load failures and lock waits.

Package versions move with the fleet's nixpkgs lock, not with local source overrides. Artifact revisions move through
the normal pinned-version review. Publication alone does not restart a running model server.

## State and restoration

There are no helper-model accounts, databases or service-owned persistent outputs. Gateway credentials belong to the
gateway module. Model artifacts are neither backed up nor copied into the binary cache; their pinned sources recreate
them.

After reinstalling a host, restore its configuration and any credentials required by gated artifacts, then run:

```console
sudo prefetch-model-files
sudo systemctl restart llama-swap.service
```

Confirm that every artifact's `current` link resolves and that the embedding, generation and edit checks succeed. If an
upstream no longer serves a required revision and no local copy survives, that exact artifact cannot be reconstructed
from the fleet's backups.
