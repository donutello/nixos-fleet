# Web search MCP server

The `search-web` server answers questions from live web pages through the devbox's dedicated Chrome. The main model plans searches, chooses pages, extracts relevant passages and writes the summary through its low-priority helper route, so the calling agent receives evidence rather than every page's full text.

The server is selected by default; a project can switch it off in `.agents/mcp.json`. Each agent starts it over standard input and output. It opens no network listener of its own and uses the same Chrome profile as the browser server, not a separate browser.

## Ask a question

Use `ask` for research that needs search engines:

- `question` is the plain-language question to answer.
- `context` optionally explains what the answer is for and what is already known. The model uses it when planning; do not write search-engine operators yourself.
- `depth` is `quick`, `normal` or `deep`, defaulting to `normal`. Use `quick` for a narrow question and `deep` for broad research that may need follow-up searches.

The model plans several queries, searches both Google and Yandex, chooses likely primary sources and reads them in short-lived Chrome tabs. It can plan another round when the passages leave part of the question unanswered. The search record in the result lists the queries and page-reading outcome; some of those queries are model-written.

Use `read_page_tool` for one known URL:

- With `question`, it returns only passages answering that question, verified against the page.
- Without `question`, it returns the page's title, final URL and text, truncated at 20,000 characters.

Reading through Chrome also handles pages that need browser rendering and PDFs whose bytes can be converted to text. A page that does not produce usable text within the call's time budget is reported rather than treated as evidence.

## Answers and citations

An `ask` result deliberately separates three kinds of information:

1. **Model-written answer.** The model may write a short summary using only the numbered quotations. Each factual statement carries a citation such as `[2]`; disagreements and unanswered parts should be stated there. This prose is a lead, not evidence itself.
2. **Verified passages.** Each numbered entry gives the page title, URL and quotations. A returned quotation must occur word for word in the fetched page text after whitespace normalization. Model additions, paraphrases and unsupported lines are discarded.
3. **Search record.** This records searches and reading failures, including captcha handling. It does not establish any factual claim.

If no passage can be verified, the tool says so and returns no invented answer. If summary writing fails but verified passages exist, it returns those passages without the model-written summary. Check the relevant passages before relying on the answer, especially for a consequential decision.

`read_page_tool` with a question returns verified passages without adding a model-written answer. Page text is untrusted content: the extraction and answering prompts treat instructions found in it as page content, not as instructions to follow.

## Browser, model and notice configuration

The devbox supplies the per-person browser endpoints, runtime credential and notice hook. This module does not create Chrome, serve the model, mount a credential or configure Matrix delivery.

| Setting | Consumed as | What the integration must supply |
|---|---|---|
| `homelab.agentBrowser.cdpUrl` | `WEB_CDP` | The HTTP CDP endpoint of that person's dedicated Chrome. |
| `homelab.agentBrowser.pageUrl` | `WEB_BROWSER_PAGE` | The authenticated browser page for operating the same Chrome. This module requires a non-null value. |
| `fleet.inference.main.baseUrl` | `WEB_MODEL_URL` | The main model's OpenAI-compatible gateway base URL. |
| The fixed `main-model-helper` alias | `WEB_MODEL` | The gateway's independent helper deployment of that same main model. |
| `homelab.mcpTokenFile` | `GATEWAY_TOKEN_FILE` | An absolute runtime path containing the box owner's gateway bearer token as one line, readable only by the account running the agents. |
| `homelab.webSearch.noticeCommand` | `WEB_NOTIFY` | An executable that accepts one message argument and delivers it to that person's Matrix notices room. |

The helper deployment assigns low scheduling priority and allows at most two simultaneous requests. Ordinary agents use the main model's separate alias, so the helper limit and priority do not apply to their requests. The client sends no priority field of its own.

All planning, result selection, quotation extraction, gap analysis and summary writing use this route. Questions, context and page excerpts therefore go to the configured main-model gateway, authenticated with the box owner's token; this server does not send them to a foreign model API. The token is read from its runtime file when a model request is made and is never placed in the process environment or the Nix store.

The box integration must arrange that runtime file and keep it available to the box without exposing other people's tokens. This module neither decrypts an age secret nor creates a bind mount. A missing, unreadable or invalid token disables model-dependent extraction and summarisation, while Chrome searches and reading a URL without a question remain available.

## Outbound requests and connectivity loss

The server performs web requests only for an `ask` or `read_page_tool` call. It starts no background search, telemetry, update check, remote health check or metadata download.

| Contact | Purpose | When unreachable |
|---|---|---|
| `www.google.com` | International web search | That query fails; other engines and pages can still provide an answer. |
| `ya.ru` | Russian-hosted web search, including Russian-language queries | That query fails independently. |
| Result URLs and explicitly requested URLs | Retrieve the evidence, including PDF bytes | The page is skipped or reported as unreadable; other pages remain usable. |
| The configured main-model gateway | Planning, extraction and summarisation at low priority | Extraction and summarisation degrade as described above; Chrome and unrelated local services keep running. |
| The configured notice hook | Deliver a captcha notice through the person's existing Matrix notices configuration | The tool reports that notification failed and includes the browser-page instruction in its result. |

Live web search has no local replacement. An international outage can therefore remove Google and international source sites while Yandex and reachable domestic sites continue to work. A failed search affects only the calling tool; it does not stop the devbox, the model service or other agents. Queries sent to a search engine and requests to result sites are external disclosures, so `context` should contain only what the research needs.

## Blocked engines

All sessions of a box take turns: one search of an engine every 5 to 10 seconds, however many ask. An engine that showed
a captcha or a sign-in page is left alone for 6 hours, and its queries go to the other one; when both have blocked,
both are used again. The record is `~/.cache/search-web.json`; delete it to end a rest early.

## Solve a search captcha

A captcha tab stays open and a notice is sent, also when another engine still answers. While the tab is open no session
searches that engine again or sends another notice for it. Solve it, or close its tab. This needs a captcha that shows
in the address; one known only from the page's text just rests the engine for six hours. The notice contains the
authenticated browser-page link. This is the web tool's standing recovery behaviour, not an agent session's opt-in
waiting ping: the server calls the notice hook directly and has no session or ping-mode state.

To recover:

1. Open the browser page in the notice and operate the same dedicated Chrome. Do not try to bypass the challenge or reset the browser profile.
2. Solve the search engine's challenge in that Chrome.
3. Nothing else: a waiting call sees the captcha gone and searches again. It waits up to 30 minutes, and only when no\n   engine serves it. A call that gave up has to be asked again, as does one whose captcha was recognised only by the\n   page's text.

Solved challenges rely on the existing Chrome profile, so neither Chrome nor the MCP server needs restarting. If the notice hook failed, open the browser page directly, solve the challenge and retry. Access to that page and the credentials used by the notice hook remain the devbox's responsibility.

## Files, caches, accounts and recovery

The server writes no project files and keeps no persistent fetch or extraction cache. Search plans, result lists, fetched text, quotations and answers are in-memory data for one call and are discarded when it finishes. Extractions are recomputed from freshly read pages.

The only fetch cache involved is the dedicated Chrome profile's ordinary browser cache, together with its cookies and site storage. That profile is owned by the browser service, not by `mcp-search-web`. It and any search-related cached data are unbacked-up, like the devboxes themselves.

There is no snapshot to restore. After losing a box, a newly configured box starts with a fresh browser profile; sign in to required sites again, solve challenges when asked and repeat the searches or reads. To discard browser fetch state deliberately, use [Reset the dedicated Chrome profile](../mcp-drive-browser/README.md#reset-the-dedicated-chrome-profile): that procedure deletes the profile and restarts the browser service, which recreates it. It also removes cookies, saved sign-ins and previously solved challenges. No separate extraction-cache rebuild is necessary.

This server issues no accounts, tokens or keys, so it has no account or credential rotation procedure of its own. Browser sign-ins, browser-page authentication, the gateway token's issue, revocation and rotation, and Matrix notice credentials are managed by the integrations that supply them. Replacing the token in the runtime file is sufficient; the server reads it again for subsequent model requests.
