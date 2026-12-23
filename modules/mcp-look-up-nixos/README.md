# NixOS lookups

`mcp-look-up-nixos` gives agents reference lookups for NixOS and related ecosystems. It is selected by default; a project can switch the `look-up-nixos` entry off or on in `.agents/mcp.json`. The generated command is `mcp-look-up-nixos`.

Each agent starts its own process and speaks to it over standard input and output. The server opens no network listener and holds no per-user credentials.

Use lookup results to find candidates before writing Nix, not as a description of this checkout. The repository's own evaluation remains authoritative for the options, package versions and store paths its machines actually use. The server package moves with `flake.lock`; its self-update check is disabled.

## Lookup scope

The server exposes two tools:

| Tool | What it answers |
|---|---|
| `nix` | `search`, `info`, `stats`, `browse`, `channels`, `flake-inputs`, `cache` and `store` requests |
| `nix_versions` | Package version history from NixHub: versions, attribute paths, platforms and the nixpkgs commits that shipped them |

`browse` walks option hierarchies for Home Manager, nix-darwin, Nixvim, NVF and Noogle. `store` and `flake-inputs` are local operations; the other actions use the following remote sources.

| Source or action | Coverage | Remote endpoint |
|---|---|---|
| `cache` | Resolves a package through NixHub, then checks that system's NAR information on the public NixOS cache | `https://search.devbox.sh` and `https://cache.nixos.org` |
| `channels` | Lists discovered NixOS channels and, where available, their nixpkgs branch heads | `https://search.nixos.org/backend` and `https://api.github.com` |
| `darwin` | The published nix-darwin option manual | `https://nix-darwin.github.io/nix-darwin/manual/index.html` |
| `flakes` | Flake search and statistics | `https://search.nixos.org/backend` |
| `flakehub` | FlakeHub flake and version searches | `https://api.flakehub.com` |
| `home-manager` | The published Home Manager option manual | `https://nix-community.github.io/home-manager/print.html` |
| `nix-dev` | nix.dev search results and source documents | `https://nix.dev/searchindex.js` and documents below `https://nix.dev` |
| `nixhub` | NixHub package searches and resolution; also backs `nix_versions` and `cache` | `https://search.devbox.sh` |
| `look-up-nixos` | NixOS packages, options and programs, channel statistics and channel discovery | `https://search.nixos.org/backend` |
| `nixvim` | The published Nixvim option chunks | `https://nix-community.github.io/nixvim/search/data/options/chunks` |
| `noogle` | The published Noogle catalogue | `https://noogle.dev/api/v1/data` |
| `nvf` | The published NVF option document | `https://nvf.notashelf.dev/options.html` |
| `wiki` | NixOS Wiki searches and pages through its MediaWiki API | `https://wiki.nixos.org/w/api.php` |

The `channels` action requests `repos/NixOS/nixpkgs/commits/` followed by the branch name on `api.github.com`. The `cache` action checks only `cache.nixos.org`; it does not report whether the fleet's own binary cache contains a path.

## Channels and freshness

Only `source=nixos` takes a channel. Its `channel` argument defaults to `unstable` and also accepts a release number, `stable` or `beta`. The server discovers channel aliases from search.nixos.org and chooses the highest available generation. `stable` and `beta` resolve to the newest discovered release.

The other option catalogues have no channel selector: they use their single published documents. Nixvim and NVF therefore describe their latest published documentation, not a release selected from this checkout. The `flakes` source is the exception to live index selection: its package-fixed index is `latest-44-group-manual`.

A locked server package does **not** lock these remote answers. A channel alias, published manual, FlakeHub result or NixHub answer can change without a repository change. Even the package-fixed flakes index is an upstream search index, not this flake's nixpkgs revision. Likewise, NixHub's commit history identifies upstream nixpkgs revisions; it does not prove which revision or package version this checkout evaluates to.

## Local lookups and checkout evaluation

Two actions can inspect local material:

- **`flake-inputs`** requires `flake.nix` and `nix` on `PATH`. If `source` is not one of the named remote sources, it is treated as the flake directory; otherwise the directory defaults to the server process's working directory, normally the project from which the agent launched it. The action runs `nix flake archive --json` with the required experimental features enabled, with a 60-second limit, and can then list or read the resulting input store paths.
- **`store`** lists a directory or reads a file at an explicitly supplied `/nix/store/...` path without invoking Nix. After resolving symbolic links, the path must still be inside `/nix/store`. File reads are limited to 1 MiB and binary files are refused.

Archiving a flake evaluates its input metadata; it does not evaluate a NixOS configuration, select one of this repository's hosts or compare remote options with the checked-out configuration. Nix copies the flake and its inputs into the store and fetches any inputs that are not already available, so this action can make the outbound fetches described by that flake even when no index lookup is requested.

An explicit store query can read an installed configuration or package if its store path is already known. Neither local action discovers the running configuration, reads `/etc/nixos` as a configuration source or evaluates the caller's checkout automatically. To establish what this repository provides, evaluate the intended attribute in the checkout or run its own checks rather than inferring it from an index result.

The server itself writes no project files. Store population and Nix's own caches from `flake-inputs` are Nix activity, not project output or an mcp-look-up-nixos lookup cache.

## Outbound requests and outages

Startup performs no index request, so the server starts and answers its MCP handshake while every remote index is unavailable. Requests happen when a tool call needs an index or fills a process-local cache. At the locked version, the server and its runtime have no telemetry or analytics requests beyond the lookup paths above. The disabled FastMCP update check also prevents its otherwise possible request to `https://pypi.org/pypi/fastmcp/json`.

When a remote source is unavailable:

- The affected tool call returns an in-band error instead of terminating the server. There is no automatic retry of the failed request; the applicable request or subprocess timeout is between 4 and 60 seconds, depending on the operation.
- A failure is isolated to its source. Other remote sources remain usable, as do `store` and `flake-inputs` when their local inputs and any required Nix fetches are available.
- If NixOS channel-alias discovery fails, NixOS lookups temporarily use the package's fallback alias map. The `channels` action marks this with a warning. This fallback does not make searches independent of search.nixos.org: if that host is down, those searches still return errors.
- A process that has already loaded the Home Manager, nix-darwin, Nixvim, NVF, nix.dev or Noogle catalogues can continue answering from memory during an outage. A fresh process has no disk copy to fall back to, and NixOS search results are not cached for offline answers.

## State, credentials and recovery

There are no fleet accounts, issued API keys or tokens for this server, so there is nothing to enrol, revoke or rotate.

All mcp-look-up-nixos lookup caches are process-local memory:

- Option and document catalogues are fetched on first use and retained without refresh for the rest of the process.
- Successful channel discovery is memoized, with a five-minute recheck after an observed rollover. Failed discovery uses fallback channels for a 30-second cooldown before another discovery attempt; fallback results are not memoized.
- GitHub branch-head answers expire after ten minutes.

Restarting the server discards all of this state. It is disposable and is rebuilt on demand by later lookups; none of it is backed up or restored. Project selection in `.agents/mcp.json` is project configuration, not server state.

FastMCP's update-check cache would be `${XDG_DATA_HOME:-~/.local/share}/fastmcp/version_cache.json`, with `FASTMCP_HOME` able to change its base directory. Because update checks are off here, this deployment neither reads nor writes that file. There is no mcp-look-up-nixos on-disk lookup cache to clean, preserve or rebuild after a loss.
