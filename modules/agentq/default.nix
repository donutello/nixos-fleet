{
  lib,
  modules,
  pkgs,
  ...
}:

let
  containerModule =
    { devbox, ... }:
    let
      person = devbox.user;
      inherit (devbox) home workspace;

      runtimeData = pkgs.writeText "agentq-${person}.json" (
        builtins.toJSON {
          bash = lib.getExe pkgs.bash;
          boxqModule = "/etc/boxq/boxq.py";
          git = lib.getExe pkgs.git;
          inherit home person workspace;
          noticeSocket = "/run/agent-pings-notices/${person}.sock";
          policy = "/etc/t3code/policy.json";
          python = lib.getExe pkgs.python3;
          queue = "${home}/.config/boxq/queue.toml";
          ticket = lib.getExe pkgs.homelab.ticket;
        }
      );

      library = lib.fileset.toSource {
        fileset = lib.fileset.unions [
          ./agentq.py
          ./questions.py
          ./tickets.py
        ];
        root = ./.;
      };

      agentq = pkgs.writeShellApplication {
        name = "agentq";
        text = ''
          exec ${pkgs.python3}/bin/python3 ${library}/agentq.py --config /etc/agentq/config.json "$@"
        '';
      };
    in
    {
      environment = {
        etc = {
          "agentq/config.json".source = runtimeData;
        }
        // lib.genAttrs' [ "agentq.py" "questions.py" "tickets.py" ] (
          # The sessions' workers, `delegate` and the ticket skills load these.
          name: lib.nameValuePair "agentq/${name}" { source = "${library}/${name}"; }
        );
        systemPackages = [
          agentq
          pkgs.homelab.ticket
        ];
      };

      systemd.services.agentq = {
        after = [
          "agent-runtime-install.service"
          "boxq.service"
        ];
        description = "Run this box's ticket sessions through boxq";
        environment = {
          GIT_TERMINAL_PROMPT = "0";
          HOME = home;
          PYTHONUNBUFFERED = "1";
        };
        # Checks run what their writer ran in a shell of this box.
        path = [
          "/run/wrappers"
          "/etc/profiles/per-user/${person}"
          "/run/current-system/sw"
        ];
        requires = [
          "agent-runtime-install.service"
          "boxq.service"
        ];
        serviceConfig = {
          ExecStart = "${agentq}/bin/agentq run";
          Group = "users";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ReadWritePaths = [
            home
            workspace
          ];
          Restart = "always";
          RestartSec = 5;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
          ];
          UMask = "0077";
          User = person;
          WorkingDirectory = workspace;
        };
        wantedBy = [ "multi-user.target" ];
      };
    };
in
{
  imports = [
    modules.agent-pings
    modules.agent-runtime
    modules.boxq
  ];

  config.homelab.devbox.containerModules = [ containerModule ];
}
