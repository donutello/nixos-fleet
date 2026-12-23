{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  user = "config-builds";
  stateDirectory = "/var/lib/${user}";

  configBuilds = pkgs.writeShellApplication {
    name = "config-builds";
    runtimeInputs = [
      config.nix.package
      config.programs.ssh.package
      pkgs.coreutils
      pkgs.git
      pkgs.util-linux
    ];
    text = builtins.readFile ./config-builds.sh;
  };

  service = mode: description: {
    after = [ "network-online.target" ];
    inherit description;
    environment = {
      GIT_AUTHOR_EMAIL = "${user}@${config.networking.hostName}.${fleet.domain}";
      GIT_AUTHOR_NAME = user;
      GIT_COMMITTER_EMAIL = "${user}@${config.networking.hostName}.${fleet.domain}";
      GIT_COMMITTER_NAME = user;
      HOME = stateDirectory;
      REPOSITORY = fleet.configRepository.url;
    };
    # A switch installs what a run built, so it must not end a run that is still building.
    restartIfChanged = false;
    serviceConfig = {
      ExecStart = "${lib.getExe configBuilds} ${mode}";
      LoadCredential = "key:${config.age.secrets.config-write-key.path}";
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      StateDirectory = user;
      StateDirectoryMode = "0750";
      # Far beyond any real run: one that hangs has to fail and be reported, since the other mode waits for its lock.
      TimeoutStartSec = "12h";
      Type = "oneshot";
      User = user;
    };
    wants = [ "network-online.target" ];
  };
in
{
  age.secrets.config-write-key.file = secrets + "/${config.networking.hostName}/config-write-key.age";

  systemd = {
    services = {
      config-builds = service "main" "Build every machine from the configuration's main branch";
      config-lock = service "lock" "Move the configuration's lock to versions with which every machine builds";
    };

    timers = {
      config-builds = {
        timerConfig.OnCalendar = "*:0/5";
        wantedBy = [ "timers.target" ];
      };
      # Four hours before the servers install main.
      config-lock = {
        timerConfig.OnCalendar = "01:00";
        wantedBy = [ "timers.target" ];
      };
    };
  };

  users = {
    groups.${user} = { };
    users.${user} = {
      group = user;
      home = stateDirectory;
      isSystemUser = true;
    };
  };
}
