{
  config,
  lib,
  pkgs,
  ...
}:

let
  tokenEnvironment = lib.optionalAttrs (config.homelab.mcpTokenFile != null) {
    GATEWAY_TOKEN_FILE = config.homelab.mcpTokenFile;
  };

  serverType = lib.types.submodule (
    { config, name, ... }:
    {
      options = {
        command = lib.mkOption {
          description = "Executable and arguments for one server process, reached over standard input and output.";
          type = lib.types.nonEmptyListOf lib.types.str;
        };

        enabledByDefault = lib.mkOption {
          description = "Whether a project uses this server unless its own MCP selection says otherwise.";
          type = lib.types.bool;
        };

        environment = lib.mkOption {
          default = { };
          description = "Environment variables set only for the server process.";
          type = lib.types.attrsOf lib.types.str;
        };

        everywhere = lib.mkOption {
          default = false;
          description = "Whether opencode has the server in any folder, not only in a project that selects it.";
          type = lib.types.bool;
        };

        launcher = lib.mkOption {
          description = "The package providing this entry's mcp-<name> command.";
          readOnly = true;
          type = lib.types.package;
        };

        rules = lib.mkOption {
          default = null;
          description = "How an agent uses this server, added to the instructions of each project that has it on.";
          type = lib.types.nullOr lib.types.path;
        };

        stdio = lib.mkOption {
          description = "Client-neutral command metadata for starting this server over standard input and output.";
          readOnly = true;
          type = lib.types.attrs;
        };
      };

      config = {
        launcher = pkgs.writeShellScriptBin "mcp-${name}" ''
          exec ${pkgs.coreutils}/bin/env ${
            lib.escapeShellArgs (
              (lib.mapAttrsToList (variable: value: "${variable}=${value}") (
                tokenEnvironment // config.environment
              ))
              ++ config.command
            )
          } "$@"
        '';

        stdio = {
          args = [ ];
          command = lib.getExe config.launcher;
        };
      };
    }
  );
in
{
  options.homelab = {
    mcp = lib.mkOption {
      default = { };
      description = "Fleet tool servers keyed by name, each providing an mcp-<name> command and stdio client metadata.";
      type = lib.types.attrsOf serverType;
    };
    mcpTokenFile = lib.mkOption {
      default = null;
      description = "File with the bare AI gateway token of whoever runs the servers, for those that ask a model.";
      type = lib.types.nullOr lib.types.str;
    };
  };

  config.environment.systemPackages = lib.mapAttrsToList (
    _: server: server.launcher
  ) config.homelab.mcp;
}
