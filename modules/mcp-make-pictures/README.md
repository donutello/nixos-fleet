# Image generation and editing

The `make-pictures` MCP server generates pictures from descriptions and edits masked regions of existing pictures. Each call
produces one PNG and saves it as a new file inside the current project. Both operations use the image model's full
configured step count; neither tool selects a reduced-step or turbo variant.

## Enable and authenticate

`make-pictures` is not enabled by default. A project opts in by enabling the registry entry named `make-pictures` in its
`.agents/mcp.json`; the box translates that selection into each agent's configuration. Its command is `mcp-make-pictures`.

It has no account or key of its own and uses the box owner's gateway token, which
[every tool server gets the same way](../mcp-servers/README.md#add-a-server). A missing or invalid token file makes a tool call fail.
[The web edge README](../nginx-edge/README.md#issue-rotate-or-revoke-a-personal-token) issues, rotates and revokes tokens.

## Generate a picture

Call `generate` with:

- `prompt`: the subject, style, composition, lighting and any text to draw;
- `path`: a new output path inside the current project;
- `size`: the output dimensions as `WIDTHxHEIGHT`.

Generation can wait for the shared GPU and for the image model to load; see [Waiting and failures](#waiting-and-failures).

## Edit a masked region

Call `edit` with:

- `image`: the source image, absolute or relative to the current directory;
- `mask`: a mask image with the same dimensions as the source, preferably grayscale;
- `prompt`: what the marked region should become;
- `path`: a new output path inside the current project;
- `size`: optionally, output dimensions as `WIDTHxHEIGHT`.

White mask pixels select the region to replace; black pixels select what to keep. Upload the mask directly: do not
invert it or encode it into the source image's alpha channel. Neither input is modified.

For round-by-round editing, use the previous output as the next source image, supply a mask for the next region and
choose another new output path. This retains every earlier round instead of replacing it.

For both tools, the service validates each requested axis from 1 through 4096. Use dimensions divisible by 32 for this
model. When an edit omits `size`, the source image's dimensions establish the output dimensions.

## Output and retained data

The server treats its current working directory as the project root. Relative output paths resolve there; an absolute
output path must also resolve inside it. Parent directories are created as needed. An existing output is never
overwritten, and the output file is created exclusively when a valid image response arrives.

The tools' image, mask and output arguments do expand `~`.

Generated pictures are project data, not image-service state. The image service provides no separate backup or restore
copy. Preserve needed pictures with the project's own retained data; a picture left only on an unbacked-up devbox is
lost with that box.

## Waiting and failures

llama-swap loads the image model when a request names it and unloads it after inactivity. A generation or edit queues
while another helper model or GPU job holds the shared card, then waits while the image model starts. The router's
readiness wait, the MCP client's timeout and the gateway's request allowance are each one hour. Neither the gateway nor
this MCP server silently retries a failed inference request.

A model-start failure can produce HTTP 500, including a health-check timeout; the next request starts another load and
waits again. HTTP 503 can report `all inference is paused` or a process that is not ready, while HTTP 404 means no route
matched the requested model. The MCP server turns every non-success HTTP response into a failed tool call containing
the status and response text; it does not save an output file from that response.

If the client times out, that call has no response from which to save a PNG. A timeout is not proof that the server
cancelled the underlying work, so check whether image work is still active before submitting another request rather
than assuming the first one stopped.
