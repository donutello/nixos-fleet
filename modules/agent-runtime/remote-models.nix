{
  config,
  lib,
  pkgs,
  ...
}:

let
  models = config.homelab.remoteModels;
in
{
  options.homelab.remoteModels = lib.mkOption {
    default = { };
    description = ''
      Models on machines the box reaches only through a SOCKS5 proxy, each offered by opencode as a provider of the
      attribute's name. The box listens on the loopback `port` and passes each connection through the proxy.
    '';
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          address = lib.mkOption {
            description = "The model server's address, as the proxy sees it.";
            type = lib.types.str;
          };
          contextTokens = lib.mkOption {
            description = "The context one request gets.";
            type = lib.types.ints.positive;
          };
          description = lib.mkOption {
            description = "The provider's name as a person reads it.";
            type = lib.types.str;
          };
          keyFile = lib.mkOption {
            description = "A file in the box holding the server's API key, readable by the box user.";
            type = lib.types.str;
          };
          model = lib.mkOption {
            description = "The model's identifier on the server.";
            type = lib.types.str;
          };
          outputTokens = lib.mkOption {
            description = "The longest answer to ask for, thinking included.";
            type = lib.types.ints.positive;
          };
          port = lib.mkOption {
            description = "The server's port, and the one the box listens on.";
            type = lib.types.port;
          };
          reasoningEfforts = lib.mkOption {
            default = [ ];
            description = "The thinking levels the server takes. Empty leaves them to opencode.";
            type = lib.types.listOf lib.types.str;
          };
          proxy = lib.mkOption {
            description = "The SOCKS5 proxy, as host:port.";
            type = lib.types.str;
          };
        };
      }
    );
  };

  config.systemd = {
    sockets = lib.mapAttrs' (
      name: model:
      lib.nameValuePair "remote-model-${name}" {
        listenStreams = [ "127.0.0.1:${toString model.port}" ];
        socketConfig.Accept = true;
        wantedBy = [ "sockets.target" ];
      }
    ) models;

    services = lib.mapAttrs' (
      name: model:
      lib.nameValuePair "remote-model-${name}@" {
        description = "One connection to the ${name} model";
        serviceConfig = {
          DynamicUser = true;
          ExecStart = "${pkgs.netcat-openbsd}/bin/nc -N -X 5 -x ${model.proxy} ${model.address} ${toString model.port}";
          StandardError = "journal";
          StandardInput = "socket";
        };
      }
    ) models;
  };
}
