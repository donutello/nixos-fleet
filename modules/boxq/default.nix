{
  config,
  fleet,
  lib,
  modules,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.boxq;
  devboxCfg = config.homelab.devbox;

  containerModule =
    { devbox, ... }:
    let
      person = devbox.user;
      inherit (devbox) home;
      stateDirectory = "${home}/.local/state/boxq";
      configDirectory = "${home}/.config/boxq";
      socketPath = "${stateDirectory}/boxq.sock";

      queueDefaults = pkgs.writeText "boxq-queue-${person}.toml" ''
        levels = ["high", "normal", "low"]

        [memory]
        # Agent work must leave room for its person and the box's ordinary services.
        reserve_gb = 6.0
        default_gb = 1.0
        history = 10

        [projects]

        [pools.local]
        kind = "local"
        api_base = ${builtins.toJSON cfg.localApiBase}
        token = ${builtins.toJSON cfg.localTokenPath}
        max = 4
      '';

      roleDefaults = pkgs.writeText "boxq-roles-${person}.toml" ''
        [writer]
        pool = "local"
        model = ${builtins.toJSON cfg.localModel}

        [checker]
        pool = "local"
        model = ${builtins.toJSON cfg.localModel}

        [cheap-reader]
        pool = "local"
        model = ${builtins.toJSON cfg.localModel}
      '';

      runtimeData = pkgs.writeText "boxq-${person}.json" (
        builtins.toJSON {
          defaults = {
            queue = queueDefaults;
            roles = roleDefaults;
          };
          memoryCurrent = "/sys/fs/cgroup/memory.current";
          memoryLimit = devboxCfg.boxes.${person}.memoryMax;
          queue = "${configDirectory}/queue.toml";
          roles = "${configDirectory}/roles.toml";
          socket = socketPath;
          state = stateDirectory;
        }
      );

      boxq = pkgs.writeShellApplication {
        name = "boxq";
        text = ''
          exec ${pkgs.python3}/bin/python3 /etc/boxq/boxq.py "$@"
        '';
      };
    in
    {
      environment = {
        etc = {
          "boxq/boxq.json".source = runtimeData;
          "boxq/boxq.py".source = ./boxq.py;
        };
        sessionVariables.BOXQ_SOCKET = socketPath;
        systemPackages = [ boxq ];
      };

      homelab.mcpTokenFile = cfg.localTokenPath;

      systemd.services = {
        boxq = {
          after = [ "boxq-install.service" ];
          description = "Admit agent sessions across this box's projects";
          environment.PYTHONUNBUFFERED = "1";
          requires = [ "boxq-install.service" ];
          serviceConfig = {
            ExecStart = "${pkgs.python3}/bin/python3 /etc/boxq/boxq.py --config /etc/boxq/boxq.json serve";
            Group = "users";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ReadWritePaths = [ home ];
            Restart = "always";
            RestartSec = 2;
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
            ];
            TimeoutStopSec = 10;
            UMask = "0077";
            User = person;
          };
          wantedBy = [ "multi-user.target" ];
        };

        boxq-install = {
          description = "Install missing owner-editable queue configuration";
          serviceConfig = {
            ExecStart = "${pkgs.python3}/bin/python3 /etc/boxq/boxq.py --config /etc/boxq/boxq.json install";
            Group = "users";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ReadWritePaths = [ home ];
            RemainAfterExit = true;
            Type = "oneshot";
            UMask = "0077";
            User = person;
          };
        };
      };
    };
in
{
  imports = [ modules.devbox ];

  options.homelab = {
    boxq = {
      localApiBase = lib.mkOption {
        default = fleet.inference.main.baseUrl;
        description = "OpenAI-compatible API base granted to roles assigned to the local pool.";
        type = lib.types.str;
      };
      localModel = lib.mkOption {
        default = "main-model-worker";
        description = "Model identifier written into the initial owner-editable role mapping.";
        type = lib.types.str;
      };
      localTokenPath = lib.mkOption {
        default = "/run/agent-memory/gateway-token";
        description = "Read-only bearer-token file mounted into each box for the local gateway.";
        type = lib.types.str;
      };
    };
    devbox.containerModules = lib.mkOption {
      apply = containerModules: containerModules ++ [ containerModule ];
    };
  };

  config = {
    age.secrets = lib.mapAttrs' (
      person: _:
      lib.nameValuePair "llm-${person}" {
        file = lib.mkDefault (secrets + "/shared/llm-${person}.age");
      }
    ) devboxCfg.boxes;

    assertions = lib.mapAttrsToList (person: box: {
      assertion = builtins.match "[0-9]+[KMGT]?" box.memoryMax != null;
      message = "boxq requires ${person}'s devbox memoryMax to be an absolute systemd size such as 18G.";
    }) devboxCfg.boxes;

    containers = lib.mapAttrs' (
      _person: box:
      lib.nameValuePair box.containerName {
        bindMounts.${cfg.localTokenPath} = {
          hostPath = config.age.secrets."llm-${_person}".path;
          isReadOnly = true;
        };
      }
    ) devboxCfg.boxes;
  };
}
