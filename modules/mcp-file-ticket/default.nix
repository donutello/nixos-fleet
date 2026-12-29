# Lets any agent file a ticket about the infrastructure, also one that may not write outside its session folder.
{
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [ ../mcp-servers ];

  options.homelab.ticketsFolder = lib.mkOption {
    default = "/workspace/tickets";
    description = "Where the box's agents file tickets about the infrastructure; its person reads them there.";
    type = lib.types.str;
  };

  config.homelab.mcp.file-ticket = {
    command = [
      "${pkgs.python3.withPackages (ps: [ ps.mcp ])}/bin/python3"
      "${./server.py}"
    ];
    enabledByDefault = true;
    environment.TICKETS_FOLDER = config.homelab.ticketsFolder;
    everywhere = true;
  };
}
