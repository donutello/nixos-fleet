{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.backup;
  hostName = config.networking.hostName;
  secretFile = host: name: secrets + "/${host}/${name}.age";
  restPort = 8000;
  repositoryDirectory = "/var/lib/restic";
  databaseNames = lib.sort lib.lessThan (lib.unique (config.homelab.database.databases or [ ]));
  databaseDumpCommands = lib.concatMapStrings (
    database:
    "${pkgs.systemd}/bin/systemctl start ${lib.escapeShellArg "postgresqlBackup-${database}.service"}\n"
  ) databaseNames;
  prepareCommand = lib.concatStringsSep "\n" (
    lib.filter (command: command != "") [
      cfg.preBackup
      databaseDumpCommands
    ]
  );
  hostKeyPaths = lib.concatMap (key: [
    key.path
    "${key.path}.pub"
  ]) config.services.openssh.hostKeys;
  statePaths = lib.sort lib.lessThan (
    lib.unique (
      cfg.folders
      ++ lib.optional (databaseNames != [ ]) config.services.postgresqlBackup.location
      ++ hostKeyPaths
      ++ [ "/etc/ssh/agenix_ed25519" ]
    )
  );
in
{
  imports = [ ../nginx-edge ];

  options.homelab.backup = {
    folders = lib.mkOption {
      default = [ ];
      description = ''
        Absolute paths of service state to include in this host's nightly backup. Service modules register their own
        folders here so moving a service also moves its backup declaration. The machine identity, declared SSH host
        keys and registered database dumps are added automatically.
      '';
      type = lib.types.listOf lib.types.str;
    };
    peer = lib.mkOption {
      description = ''
        The fleet host name of the server that receives this host's nightly snapshots. Its backup virtual-host name
        and repository-password secret are derived from this value. Every importing host sends to one peer and also
        runs its own receiving repository.
      '';
      type = lib.types.str;
    };
    postBackup = lib.mkOption {
      default = "";
      description = ''
        Shell commands collected from service modules and run as root after every start attempt, including successful
        runs, preparation or backup failures, failed checks and interruption. Commands run with set -e in the backup
        unit's environment, not in an interactive login shell.
      '';
      type = lib.types.lines;
    };
    preBackup = lib.mkOption {
      default = "";
      description = ''
        Shell commands collected from service modules and run as root before registered databases are dumped and the
        backup starts. A failing command aborts the run. Commands run with set -e in the backup unit's environment,
        not in an interactive login shell.
      '';
      type = lib.types.lines;
    };
  };

  config = {
    age.secrets = {
      restic-htpasswd = {
        file = secretFile hostName "restic-htpasswd";
        group = "restic";
        mode = "0400";
        owner = "restic";
      };
      restic-password = {
        file = secretFile hostName "restic-password";
        group = "restic";
        mode = "0400";
        owner = "restic";
      };
      # The outgoing repository is named for its receiver, whose repository password is distinct from the sender's own.
      restic-peer-password = {
        file = secretFile cfg.peer "restic-password";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      restic-rest = {
        file = secretFile hostName "restic-rest";
        group = "root";
        mode = "0400";
        owner = "root";
      };
    };

    # Creating a repository and restoring are done by hand, beside the nightly wrapper.
    environment.systemPackages = [ pkgs.restic ];

    homelab.proxy."backup-${hostName}" = {
      # Index uploads can be far larger than ordinary packs, but the receiver still needs a finite ceiling.
      clientMaxBodySize = "1g";
      logRequestTarget = true;
      # Streaming large uploads over HTTP/1.1 avoids spooling a second copy on the proxy.
      extraConfig = ''
        proxy_http_version 1.1;
        proxy_request_buffering off;
      '';
      port = restPort;
    };

    services.restic = {
      backups = {
        nightly = {
          backupCleanupCommand =
            if cfg.postBackup == "" then
              null
            else
              ''
                set -e
                ${cfg.postBackup}
              '';
          backupPrepareCommand =
            if prepareCommand == "" then
              null
            else
              ''
                set -e
                ${prepareCommand}
              '';
          # Reusing the existing cache avoids downloading a fresh metadata set for every structural check.
          checkOpts = [
            "--with-cache"
            "--stuck-request-timeout=1m"
          ];
          environmentFile = config.age.secrets.restic-rest.path;
          # A stalled request is retried after a minute rather than holding the nightly job for five.
          extraBackupArgs = [ "--stuck-request-timeout=1m" ];
          # A vanished repository must fail the run rather than become a new empty backup history.
          initialize = false;
          passwordFile = config.age.secrets.restic-peer-password.path;
          paths = statePaths;
          # Only the trusted local receiver may forget snapshots; the sender's append-only login cannot.
          pruneOpts = [ ];
          repository = "rest:https://backup-${cfg.peer}.${fleet.domain}/";
          # Checking in the same unit makes corruption or a missing repository fail the nightly backup and alert.
          runCheck = true;
          timerConfig = {
            OnCalendar = "*-*-* 03:00:00";
            Persistent = true;
            RandomizedDelaySec = "1h";
          };
        };

        retention = {
          # Prune rewrites repository files, so it runs only as the server user; a root-run prune can leave files the receiver cannot rewrite.
          createWrapper = false;
          initialize = false;
          passwordFile = config.age.secrets.restic-password.path;
          pruneOpts = [
            "--keep-daily 7"
            "--keep-weekly 4"
            "--keep-monthly 1"
          ];
          repository = repositoryDirectory;
          user = "restic";
        };
      };

      server = {
        enable = true;
        # Senders can add snapshots and manage their locks, but cannot change or delete existing history.
        appendOnly = true;
        dataDir = repositoryDirectory;
        htpasswd-file = config.age.secrets.restic-htpasswd.path;
        listenAddress = "127.0.0.1:${toString restPort}";
        # Each receiver serves one repository at its data-directory root, with no per-user subdirectory.
        privateRepos = false;
        prometheus = false;
      };
    };

    # The folder may be a disk of its own; without it the receiver must not start on an empty one.
    systemd.services.restic-rest-server.unitConfig.RequiresMountsFor = [ repositoryDirectory ];
  };
}
