{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.agentBrowser;

  # Exclusive creation keeps a tool's output path from replacing existing project work.
  # Drop this override when upstream creates output files exclusively.
  browserPackage = pkgs.homelab.chrome-devtools-mcp.overrideAttrs (previous: {
    postPatch = ''
      ${previous.postPatch or ""}
      substituteInPlace out/Default/gen/src/McpContext.js \
        --replace-fail fs.constants.O_TRUNC fs.constants.O_EXCL
      # Puppeteer writes this one itself and truncates, so the name is taken first.
      substituteInPlace out/Default/gen/src/tools/memory.js \
        --replace-fail 'await page.pptrPage.captureHeapSnapshot({' \
          "await (await (await import('node:fs/promises')).open(snapshotPath, 'wx', 0o600)).close();
              await page.pptrPage.captureHeapSnapshot({"
    '';
  });

  # The devbox owns the dedicated Chrome; attaching lets each stdio server disconnect without closing it.
  browserCommand = pkgs.writeShellScript "mcp-drive-browser" ''
    set -eu

    # Unnamed reports use the temporary directory, so it belongs to the calling project as well.
    export TMPDIR="$PWD"

    exec ${lib.getExe browserPackage} \
      --browserUrl ${lib.escapeShellArg cfg.cdpUrl} \
      --performanceCrux=false \
      --workspace "$PWD" \
      "$@"
  '';
in
{
  options.homelab.agentBrowser = {
    cdpUrl = lib.mkOption {
      description = "HTTP endpoint of the dedicated Chrome shared by one person's agents, supplied by the devbox.";
      type = lib.types.str;
    };

    pageUrl = lib.mkOption {
      default = null;
      description = "Authenticated page where the person can operate the same browser, when the devbox provides one.";
      type = lib.types.nullOr lib.types.str;
    };
  };

  config.homelab.mcp.drive-browser = {
    command = [ "${browserCommand}" ];

    enabledByDefault = true;

    # The lock is the only updater, and usage reporting is unnecessary outbound traffic.
    environment = {
      CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS = "1";
      CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS = "1";
    };

    rules = ./rules.md;
  };
}
