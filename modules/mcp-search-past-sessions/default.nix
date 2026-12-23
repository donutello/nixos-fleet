{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.memory;

  # Observation extraction is background work and must yield to the agents' interactive requests.
  # Upstream derives the worker port from the uid unless it is set; naming the port and URL together here is
  # what makes the worker's bind and every consumer's dial agree. A box is its own network namespace, so one
  # fixed loopback port cannot collide between boxes.
  workerUrl = "http://127.0.0.1:37700";

  noteTakerEnvironment = {
    CLAUDE_MEM_OPENAI_COMPAT_BASE_URL = fleet.inference.main.baseUrl;
    CLAUDE_MEM_OPENAI_COMPAT_MODEL = "main-model-helper";
    CLAUDE_MEM_PROVIDER = "openai-compatible";
    # Both would otherwise work through the person's own Claude or Codex login: notes whenever the main model is at
    # its limit, and an overview of recent work every ten minutes.
    CLAUDE_MEM_QUOTA_FALLBACK_PROVIDER = "off";
    CLAUDE_MEM_WORK_VIEW_AUTO_REFRESH = "false";
    CLAUDE_MEM_WORKER_PORT = "37700";
    CLAUDE_MEM_WORKER_URL = workerUrl;
  };

  searchEnvironment = {
    CLAUDE_MEM_CONTEXT_OBSERVATIONS = "0";
    CLAUDE_MEM_CONTEXT_SESSION_COUNT = "0";
    CLAUDE_MEM_CONTEXT_SHOW_LAST_SUMMARY = "false";
    CLAUDE_MEM_DATA_DIR = cfg.dataDir;
    CLAUDE_MEM_DISABLE_FILE_CONTEXT = "1";
    CLAUDE_MEM_MEMORY_INSTRUCTIONS_ENABLED = "false";
    CLAUDE_MEM_MEMORY_SEARCH_HOOK_ENABLED = "false";
    # A project's first session would start with a greeting that advertises the paid plan.
    CLAUDE_MEM_WELCOME_HINT_ENABLED = "false";
    CLAUDE_MEM_WORK_STATE_ENABLED = "false";
    CLAUDE_MEM_WORKER_AUTOSTART = "false";
    CLAUDE_MEM_WORKER_URL = workerUrl;
  };
in
{
  imports = [ ../mcp-servers ];

  options.homelab.memory = {
    databaseFile = lib.mkOption {
      description = "SQLite database location for the devbox's memory worker.";
      readOnly = true;
      type = lib.types.str;
    };

    dataDir = lib.mkOption {
      default = "~/.claude-mem";
      description = "Directory holding the session-memory database shared by the box's agents.";
      type = lib.types.nonEmptyStr;
    };

    noteTakerEnvironment = lib.mkOption {
      description = "Note-taker environment for the devbox-owned worker, excluding its API credential.";
      readOnly = true;
      type = lib.types.attrsOf lib.types.str;
    };

    searchEnvironment = lib.mkOption {
      description = "Search-only process environment for use by the later devbox setup.";
      readOnly = true;
      type = lib.types.attrsOf lib.types.str;
    };
  };

  # The search frontend must not spawn upstream's worker, which would open a loopback port outside the devbox's control.
  config = {
    homelab.mcp.search-past-sessions = {
      command = [
        (lib.getExe pkgs.homelab.claude-mem)
        "mcp"
      ];
      enabledByDefault = true;
      environment = cfg.searchEnvironment;
    };

    homelab.memory = {
      databaseFile = "${cfg.dataDir}/claude-mem.db";
      inherit noteTakerEnvironment searchEnvironment;
    };
  };
}
