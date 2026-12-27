{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  inherit (config.homelab.media) libraryRoot;
  filmsDirectory = "${libraryRoot}/films";
  seriesDirectory = "${libraryRoot}/series";
  origin = "https://torrent.${fleet.domain}";
  profileDir = config.services.qbittorrent.profileDir;
  apiPort = 8085;
  peerPort = 6881;
  quiPort = 7476;

  # A category is how a torrent is put into one library or the other.
  categories = pkgs.writeText "categories.json" (
    builtins.toJSON {
      films.save_path = filmsDirectory;
      series.save_path = seriesDirectory;
    }
  );

  # qui keeps its list of servers in its database only, so this adds ours once, before the sign-in is switched to Kanidm.
  register = pkgs.writers.writePython3 "qui-register" { flakeIgnore = [ "E501" ]; } (
    builtins.readFile ./register.py
  );
in
{
  imports = [
    ../jellyfin
    ../nginx-edge
    ../restic-backup
  ];

  config = {
    age.secrets = {
      # The sign-in module's declaration takes precedence when both services share a host.
      kanidm-torrent = {
        file = secrets + "/shared/kanidm-torrent.age";
        group = lib.mkDefault "root";
        mode = "0400";
        owner = lib.mkDefault "root";
      };
      torrent-session.file = secrets + "/${config.networking.hostName}/torrent-session.age";
    };

    homelab = {
      backup.folders = [
        "${profileDir}/qBittorrent/data/BT_backup"
        "/var/lib/qui"
      ];

      proxy.torrent = {
        clientMaxBodySize = "64m";
        port = quiPort;
      };
    };

    services = {
      qbittorrent = {
        enable = true;
        webuiPort = apiPort;
        torrentingPort = peerPort;
        serverConfig = {
          BitTorrent.Session = {
            # The library shows a file by its name's ending, so an unfinished one gets another.
            AddExtensionToIncompleteFiles = true;
            DefaultSavePath = filmsDirectory;
            DHTEnabled = true;
            GlobalMaxRatio = 2;
            LSDEnabled = false;
            PeXEnabled = true;
            ShareLimitAction = "Stop";
          };
          LegalNotice.Accepted = true;
          Network.PortForwardingEnabled = false;
          Preferences.WebUI = {
            Address = "127.0.0.1";
            # qui is the only door: the firewall lets nobody else on the host reach this port.
            LocalHostAuth = false;
          };
        };
      };

      qui = {
        enable = true;
        secretFile = config.age.secrets.torrent-session.path;
        settings = {
          checkForUpdates = false;
          port = quiPort;
        };
      };
    };

    networking.nftables.tables.torrent = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy accept;
          oifname "lo" tcp dport ${toString apiPort} meta skuid != { "qui", "qbittorrent", "root" } reject
        }
      '';
    };
    # The rule names users, which exist on the machine but not in the build sandbox that checks the rules.
    networking.nftables.preCheckRuleset = ''
      sed 's/skuid != { "qui", "qbittorrent", "root" }/skuid != { "root", "nobody" }/' -i ruleset.conf
    '';

    systemd.services = {
      qbittorrent = {
        serviceConfig = {
          ExecStartPre = lib.mkAfter [
            "${pkgs.writeShellScript "qbittorrent-categories" ''
              file=${profileDir}/qBittorrent/config/categories.json
              [ -e "$file" ] || install -m 0600 ${categories} "$file"
            ''}"
          ];
          UMask = "0002";
        };
        unitConfig.RequiresMountsFor = [ libraryRoot ];
      };

      qui = {
        after = [ "qbittorrent.service" ];
        wants = [ "qbittorrent.service" ];
        environment = {
          QUI__OIDC_CLIENT_ID = "torrent";
          QUI__OIDC_CLIENT_SECRET_FILE = "%d/oidc";
          QUI__OIDC_DISABLE_BUILT_IN_LOGIN = "true";
          QUI__OIDC_ENABLED = "true";
          QUI__OIDC_ISSUER = "https://login.${fleet.domain}/oauth2/openid/torrent";
          QUI__OIDC_REDIRECT_URL = "${origin}/api/auth/oidc/callback";
        };
        serviceConfig = {
          ExecStartPre = lib.mkAfter [
            "${register} ${lib.getExe config.services.qui.package} /var/lib/qui http://127.0.0.1:${toString apiPort}"
          ];
          LoadCredential = [ "oidc:${config.age.secrets.kanidm-torrent.path}" ];
          UMask = "0077";
        };
      };
    };

    users.users = {
      qbittorrent.extraGroups = [ "media" ];
      qui.extraGroups = [ "media" ];
    };
  };
}
