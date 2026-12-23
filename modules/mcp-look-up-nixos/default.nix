{
  lib,
  pkgs,
  ...
}:

{
  homelab.mcp.look-up-nixos = {
    command = [ (lib.getExe pkgs.mcp-nixos) ];
    enabledByDefault = true;

    # Upgrades arrive with the lock, and stdout must carry only the stdio protocol.
    environment = {
      FASTMCP_CHECK_FOR_UPDATES = "off";
      FASTMCP_SHOW_SERVER_BANNER = "false";
      MCP_NIXOS_TRANSPORT = "stdio";
    };
  };
}
