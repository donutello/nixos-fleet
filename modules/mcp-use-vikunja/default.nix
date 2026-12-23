{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.vikunja;

  # Vikunja serves MCP over streamable HTTP, while the registry starts a stdio child for each agent.
  # Reading the token at process start keeps it out of the Nix store and the generated client metadata.
  stdioServer = pkgs.writeShellApplication {
    name = "vikunja-mcp-stdio";
    runtimeInputs = [ pkgs.mcp-proxy ];
    text = ''
      tokenFile="$HOME/.config/mcp-use-vikunja/token"
      if [ -z "''${API_ACCESS_TOKEN:-}" ]; then
        if [ ! -s "$tokenFile" ]; then
          printf 'Set API_ACCESS_TOKEN or create %s with the Vikunja bot token.\n' "$tokenFile" >&2
          exit 1
        fi
        API_ACCESS_TOKEN="$(<"$tokenFile")"
        export API_ACCESS_TOKEN
      fi
      exec mcp-proxy --transport=streamablehttp ${lib.escapeShellArg cfg.mcpEndpoint}
    '';
  };
in
{
  imports = [ ../mcp-servers ];

  options.homelab.vikunja.mcpEndpoint = lib.mkOption {
    description = "Full Vikunja streamable HTTP MCP endpoint, including the /api/v2/mcp path. Each host importing this module sets it.";
    type = lib.types.str;
  };

  config.homelab.mcp.use-vikunja = {
    command = [ (lib.getExe stdioServer) ];
    enabledByDefault = false;
  };
}
