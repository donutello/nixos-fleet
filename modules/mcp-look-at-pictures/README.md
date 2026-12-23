# Vision MCP server

`mcp-look-at-pictures` provides the `look-at-pictures` MCP server with one tool, `look`, for an answer from the main model about local
pictures or video clips. It reads pictures directly and decodes clips locally into ordered, evenly spaced frame samples.
All media is embedded in the inference request; the model is never given an image or video URL to fetch.

## Per-project control

The registry name is `look-at-pictures`, and the server is enabled by default. A project switches it off or back on by that name in
its `.agents/mcp.json`. The box translates that one selection into the configurations for Claude Code, Codex and opencode;
keep the selection there rather than maintaining separate agent-specific server lists. See the
[MCP registry README](../mcp-servers/README.md).

## Ask about pictures and clips

`look` takes a non-empty list of paths and one non-empty question. Use a one-element list for a single picture or clip, or
supply many inputs to ask the same question about all of them. Paths may be absolute or relative to the current directory.
Inputs are numbered in the supplied order so the answer can identify the relevant ones.

Use it to find which screenshots show an error, explain what a diagram or chart says, understand why a layout breaks,
compare screenshots, or inspect a clip. It also reads text in a scan, screenshot or photo, printed or handwritten, Russian
or English; ask for a word-for-word transcription when that is what is needed.

For many pictures, ask `look` over all of them to find the few that matter, then use the agent's own vision on those when
the answer decides something. There is no separate quicker vision tool: it would ask the same model.

A clip is represented by sampled frames rather than a continuous recording. An event visible only between samples can
therefore be missed, and the tool is told not to claim otherwise.

## Check the answer yourself

The tool spares the agent's context, not its judgement. The server returns model-generated text without independently
verifying that text against the media, so every answer is a lead to check before relying on it. A successful request is
not proof that the answer is visually correct.

The agent opens the picture in its own context when:

- it is making the last check before telling its person that something works or looks right. On a page it built, the tool
  may find what to inspect, but the agent looks at the screenshot itself before calling the page done;
- a wrong answer would be costly, or the question is one of taste, such as design, spacing, colour or readability;
- the tool's answer is vague, contradicts other evidence, or does not fit the code being checked.

## Accounts and credentials

It has no account or key of its own and uses the box owner's gateway token, which
[every tool server gets the same way](../mcp-servers/README.md#add-a-server). A missing or invalid token file makes a tool call fail.
[The web edge README](../nginx-edge/README.md#issue-rotate-or-revoke-a-personal-token) issues, rotates and revokes tokens.

## State, backup and restore

The server is stateless. It stores no pictures, clips, request history, database, index or cache, and it writes no project
files. Clip frames are decoded through pipes rather than saved. There is no vision-specific state to back up and no backup
or restore procedure. Input media remains the caller's files, project selection remains in the project's
`.agents/mcp.json`, and gateway and model state belong to their respective modules. Reinstallation requires no vision-data
recovery beyond restoring the configuration and supplying the caller's credential again.
