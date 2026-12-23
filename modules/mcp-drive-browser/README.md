# Browser MCP server

The `drive-browser` server drives the devbox's dedicated Chrome. Use it to inspect pages an agent builds: screenshots, console messages and network requests. The devbox owns Chrome, so agents attach to the same browser without closing it when their MCP sessions end.

## Select a page

Call `list_pages` with no arguments to obtain the open pages and their IDs. `select_page` takes the required `pageId`; `bringToFront` optionally focuses that page.

Page-scoped tools require `pageId`, including after `select_page`. Pass the ID explicitly so concurrent agent sessions cannot inspect each other's pages by accident.

## Take screenshots

`take_screenshot {pageId}` captures the visible viewport and returns the image inline. The default format is PNG; `format` also accepts `jpeg` and `webp`. `quality` from 0 to 100 applies only to JPEG and WebP.

- Set `fullPage: true` to capture the full page instead of the viewport.
- Set `uid` to capture an element from a page-content snapshot instead. `uid` and `fullPage` cannot be combined.
- Set `filePath` to save the image instead of receiving it inline. A relative path resolves against the project directory in which `mcp-drive-browser` started. The extension is replaced with one matching the selected format.

Without `filePath`, an image of at least 2,000,000 bytes is saved instead of returned inline. It is named `screenshot.png`, `screenshot.jpeg` or `screenshot.webp` in a new `chrome-devtools-mcp-*` directory inside the project.

## Inspect the console

`list_console_messages {pageId}` lists messages recorded since the page's last navigation. Each entry prints the `msgid` needed by `get_console_message {pageId, msgid}`.

Optional list arguments:

- `types` restricts the message types returned.
- `includeStackTraces: true` adds available stack traces, capped at 50 lines each, and increases the response size.
- `includePreservedMessages: true` includes messages retained across navigations.

## Inspect network requests

`list_network_requests {pageId}` lists requests recorded since the page's last navigation. Each entry prints its `reqid`; `resourceTypes` optionally restricts the resources listed. URLs longer than 255 characters are truncated in this list, but remain available in the detailed response.

`get_network_request {pageId, reqid}` returns request and response details. If `reqid` is omitted, it returns the request currently selected in Chrome's DevTools Network panel.

Response bodies returned inline are text truncated at 10,000 characters with `... <truncated>`. Binary bodies appear as `<binary data>`, and a body no longer retained appears as `<not available anymore>`. Reading a body has a five-second limit.

To retrieve raw bodies instead, set:

- `requestFilePath` for the request body, saved with a `.network-request` extension;
- `responseFilePath` for the response body, saved with a `.network-response` extension.

### Paginate and inspect earlier navigations

Both list tools accept `pageSize` and `pageIdx`. Page indices are zero-based, and `pageIdx` is ignored unless `pageSize` is set. Without `pageSize`, the list returns everything in its current retention scope. Paginated responses identify the displayed range and give any next or previous page index.

By default, Chrome DevTools MCP retains three navigations, including the current one. `includePreservedMessages` and `includePreservedRequests` expose that retained history. URLs, status codes and headers can still trace earlier redirect hops, but earlier response bodies are generally unavailable.

## Output files and retention

Output paths must remain inside the calling project; a path escaping the allowed workspace is refused. Named writes create missing parent directories and owner-only files, and never overwrite an existing file.

Unnamed output uses a fresh `chrome-devtools-mcp-*` directory inside the project:

- an oversized screenshot produces `screenshot` with its format's extension;
- `lighthouse_audit` without `outputDirPath` produces `report` with its format's extension.

With `outputDirPath`, the Lighthouse report is written there instead. The same workspace and no-overwrite rules apply.

Nothing automatically ages or removes screenshots, body dumps, reports or these temporary directories. They remain until the project owner deletes them. Resetting Chrome does not remove them.

## Solve a captcha

Do not try to work around a challenge. Open the devbox's authenticated browser page and solve it in the same dedicated Chrome, leaving the challenged tab open.

For a web search, solve the challenge in the tab the search opened. A search that is still waiting resumes by itself when the challenge clears. If it timed out or returned the browser-page link, ask again after solving the challenge.

For a page driven by this server, solve the challenge through the browser page and then reissue the tool call. Neither Chrome nor the MCP server needs restarting.

## Reset the dedicated Chrome profile

Resetting removes the whole Chrome user-data directory: cookies, site storage, cache, history and saved sign-ins. Every site must be signed into again, and previously solved challenges must be redone when sites ask for them. Existing agent tabs are lost.

Run these commands as the box's owner in that box:

```sh
sudo systemctl stop devbox-browser
rm -rf -- "$HOME/.local/share/agent-browser"
sudo systemctl start devbox-browser
```

The profile is `/home/<box-account>/.local/share/agent-browser`, which the commands address through the owner's home directory. Stop only `devbox-browser`: killing Chrome alone would let systemd start it again immediately, while `devbox-display` must remain available for the new Chrome process.

While Chrome is stopped, browser tool calls fail and the authenticated browser page cannot operate it. Running MCP sessions can remain in place; retry their calls after Chrome starts. The browser page then shows a fresh, signed-out browser.

Project screenshots, network dumps and reports live outside the profile and are untouched by this procedure.

## Accounts, keys and backup

This service issues no accounts or keys, so there is no account, token or key lifecycle to maintain here. Access to the authenticated browser page belongs to the devbox.

Neither the Chrome profile nor the server's project artifacts are backed up with the devboxes. After losing a box, Chrome starts with a new profile; sign-ins and solved challenges must be established again, and any artifacts still needed must be regenerated.
