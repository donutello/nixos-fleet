{
  config,
  fleet,
  lib,
  modules,
  pkgs,
  ...
}:

let
  cfg = config.homelab.devbox;
  noticeSocketDirectory = "/run/agent-pings-notices";
  noticeSecretName = person: "agent-notice-${person}";

  missingNoticeSecrets = lib.filter (
    person: !(builtins.hasAttr (noticeSecretName person) config.age.secrets)
  ) (lib.attrNames cfg.boxes);

  pingCommand = pkgs.writeShellApplication {
    name = "agent-ping";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${./ping.py} --config /etc/agent-pings/config.json "$@"
    '';
  };

  containerModule =
    { devbox, ... }:
    let
      pingConfig = pkgs.writeText "agent-pings-config.json" (
        builtins.toJSON {
          inherit (devbox) home;
          noticeSocket = "${noticeSocketDirectory}/${devbox.user}.sock";
          socket = "/run/agent-pings/request.sock";
          state = "${devbox.home}/.local/state/agent-pings/state.json";
          t3 = lib.getExe' pkgs.t3code "t3";
          t3Home = "${devbox.home}/.t3";
        }
      );
    in
    {
      environment = {
        etc."agent-pings/config.json".source = pingConfig;
        systemPackages = [ pingCommand ];
      };

      systemd.services.agent-pings = {
        after = [ "devbox-sessions.service" ];
        description = "Per-session agent pings for this box";
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 ${./ping.py} --config ${pingConfig} serve";
          Restart = "always";
          RestartSec = 2;
          RuntimeDirectory = "agent-pings";
          RuntimeDirectoryMode = "0700";
          User = devbox.user;
          WorkingDirectory = devbox.home;
        };
        wantedBy = [ "multi-user.target" ];
      };
    };

  # Matrix credentials stay on the host. A box can request a notice through its own UID-owned socket,
  # but cannot read the bot token or reuse another person's room.
  noticeConfig = pkgs.writeText "agent-pings-notices.json" (
    builtins.toJSON {
      boxes = lib.mapAttrs (person: box: {
        homeserver = fleet.alerts.homeserver;
        secretPath = config.age.secrets.${noticeSecretName person}.path or null;
        inherit (box) uid;
      }) cfg.boxes;
      socketDirectory = noticeSocketDirectory;
      state = "/var/lib/agent-pings-notices/state.json";
    }
  );
in
{
  imports = [ modules.devbox ];

  config = {
    assertions = [
      {
        assertion = missingNoticeSecrets == [ ];
        message = "Agent pings require the existing host notice secrets for: ${lib.concatStringsSep ", " missingNoticeSecrets}";
      }
    ];

    containers = lib.mapAttrs' (
      _person: box:
      lib.nameValuePair box.containerName {
        bindMounts.${noticeSocketDirectory} = {
          hostPath = noticeSocketDirectory;
          isReadOnly = false;
        };
      }
    ) cfg.boxes;

    homelab.devbox.containerModules = [ containerModule ];

    # A box binds the folder at its start, which can come before the service's.
    systemd.tmpfiles.rules = [ "d ${noticeSocketDirectory} 0755 root root - -" ];

    systemd.services.agent-pings-notices = {
      after = [ "network-online.target" ];
      description = "Post opted-in agent pings to Matrix notice rooms";
      serviceConfig = {
        ExecStart = "${pkgs.python3}/bin/python3 ${./ping.py} --config ${noticeConfig} notice-serve";
        Restart = "on-failure";
        RuntimeDirectory = "agent-pings-notices";
        RuntimeDirectoryMode = "0755";
        # The boxes hold this folder open for as long as they run.
        RuntimeDirectoryPreserve = true;
        StateDirectory = "agent-pings-notices";
        StateDirectoryMode = "0700";
        User = "root";
        WorkingDirectory = "/var/lib/agent-pings-notices";
      };
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
    };
  };
}
