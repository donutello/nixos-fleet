{ lib, pkgs, ... }:

{
  imports = [ ../mcp-servers ];

  config.homelab.mcp.search-code = {
    # The embedded graph UI otherwise starts a loopback listener on first run; agents use this server over stdio only.
    command = [
      (lib.getExe pkgs.codebase-memory-mcp)
      "--ui=false"
    ];
    # The graph tools are worth their context cost only in projects that ask for them.
    enabledByDefault = false;
    rules = ./rules.md;
  };
}
