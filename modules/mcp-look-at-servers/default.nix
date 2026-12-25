{
  config,
  fleet,
  lib,
  pkgs,
  ...
}@args:

let
  servers = config.homelab.agentServers;
  python = pkgs.python3.withPackages (ps: [ ps.mcp ]);
  pinned = lib.filterAttrs (_: server: server.hostKey != null) servers;
in
{
  imports = [ ../mcp-servers ];

  options.homelab.agentServers = lib.mkOption {
    default = { };
    description = "The servers this box's agents may look at, each through a login of their own.";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          address = lib.mkOption {
            description = "Where the server answers SSH, as the box or its proxy sees it.";
            type = lib.types.str;
          };
          hostKey = lib.mkOption {
            default = null;
            description = "The server's public SSH key; null remembers the one it shows first.";
            type = lib.types.nullOr lib.types.str;
          };
          port = lib.mkOption {
            default = 22;
            description = "The server's SSH port.";
            type = lib.types.port;
          };
          proxy = lib.mkOption {
            default = null;
            description = "A SOCKS proxy to go through, as host:port, such as a tunnel's end on this box.";
            type = lib.types.nullOr lib.types.str;
          };
          readonlyShell = lib.mkOption {
            default = true;
            description = "Whether the login has the fixed commands of agent-readonly-ssh; false where the fleet doesn't run the server.";
            type = lib.types.bool;
          };
        };
      }
    );
  };

  config.homelab = {
    agentServers = lib.mapAttrs (name: address: {
      address = lib.mkDefault address;
      hostKey = lib.mkDefault (fleet.sshHostKeys.${name} or null);
    }) fleet.publicAddresses;

    # The login is the box user's, so a machine that imports this only declares the servers.
    mcp = lib.optionalAttrs (args ? devbox) {
      look-at-servers = {
        command = [
          "${python}/bin/python3"
          "${./server.py}"
        ];
        enabledByDefault = true;
        environment = {
          NC = "${pkgs.netcat-openbsd}/bin/nc";
          PATH = lib.makeBinPath [ pkgs.openssh ];
          SERVERS = "${pkgs.writeText "agent-servers.json" (builtins.toJSON servers)}";
          SERVERS_KNOWN_HOSTS = "${pkgs.writeText "agent-servers-known-hosts" (
            lib.concatStrings (lib.mapAttrsToList (name: server: "${name} ${server.hostKey}\n") pinned)
          )}";
          SERVERS_LOGIN = "${args.devbox.user}-agents";
        };
      };
    };
  };
}
