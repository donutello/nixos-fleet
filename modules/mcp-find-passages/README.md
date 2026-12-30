# Source passage search

`find-passages` searches the files an agent names, with two tools:

- `find` returns the passages closest in meaning to the question, best first; `top` defaults to 8. Similarity selects the passages but does not establish that they answer the question.
- `read` additionally has the main model read the closest passages and select relevant quotations: slower, but it misses less. It reads 32 passages by default; `chunks = 0` reads every passage.

Both accept files and directories, searching directories recursively. The first search over new or changed files extracts and embeds them, so a large initial search can take a while. Searches never modify the source files.

## Inference services

Embedding requests use the helper inference endpoint and model identifier supplied through `SOURCES_EMBED_URL` and `SOURCES_EMBED_MODEL`. With the base's helper-model serving, that identifier is a llama-swap alias for an always-loaded llama.cpp search model. The server never loads, unloads or downloads a model, or manages its GPU residency.

`read` also sends the question and selected extracted passages to the main inference endpoint configured through `SOURCES_URL` and `SOURCES_MODEL` for quotation selection.

## Source locations and verbatim quotations

Every returned passage or group of quotations is headed by its source's resolved path and a location. PDF locations use page numbers derived from the document's page breaks. Other locations are line ranges in the extracted plain text.

`find` returns the extracted passages themselves, without a model-written answer.

`read` returns only quotations that occur as exact, contiguous substrings of the extracted passages. The check includes the original whitespace and punctuation. Empty quotations, paraphrases, explanations and other model-written text that cannot be verified this way are discarded; the result summary reports discarded outputs and failed reads. Operational headings and the result summary are not source quotations.

Verification establishes that a quotation was copied exactly, not that the model selected every relevant passage or interpreted it correctly. Read the quotation in its source before relying on a consequential answer.

## Per-person project cache and restore

The server runs as the calling agent's user. For that person's project, derived search state lives in `.cache/mcp-find-passages` beneath the project's working directory. The directory is created with mode `0700`.

Each cache entry is an `.npz` archive containing:

- the extracted passage text;
- each passage's resolved source path and line or page location;
- the normalized embedding vectors; and
- the cache key that identifies the indexing inputs.

The key covers the cache format version, the source's path, size and modification time, the embedding model identifier, and the chunking and query/document prompt settings. It does not include the model file's revision. Consequently, an in-place revision update—or replacing the model behind the same identifier—leaves existing entries acceptable to the server even though their vectors came from the earlier model. Changing the identifier produces new cache keys. To re-index after a model change that retains the identifier, remove the project's cache before searching again.

A changed key produces a new entry; obsolete entries remain until the cache is removed. A good entry is never replaced:
only a missing or damaged one is written.

The archives contain readable copies of source text, not only embeddings, but no gateway token or account database. They are disposable derived data and **are not backed up**. The original files remain the authoritative copies.

Deleting `.cache/mcp-find-passages`, if it exists, and running the search again is the whole reset and restore procedure. The next search recreates the directory, extracts the named sources and embeds them again. There is no cache export, import, account recovery or server-side state to restore.

## Accounts and gateway credentials

Neither server has an account or key of its own. Both use the box owner's gateway token, which
[every tool server gets the same way](../mcp-servers/README.md#add-a-server). A missing or invalid token file makes a tool call fail.
[The web edge README](../nginx-edge/README.md#issue-rotate-or-revoke-a-personal-token) issues, rotates and revokes tokens.
