{
  config,
  fleet,
  lib,
  secrets,
  ...
}:

let
  cfg = config.homelab.torrents;
  inherit (config.homelab.media) libraryRoot;
  filmsDirectory = "${libraryRoot}/films";
  seriesDirectory = "${libraryRoot}/series";
  settingsDirectory = "${config.services.transmission.home}/.config/transmission-daemon";
  rpcPort = 9091;
in
{
  imports = [ ../jellyfin ];

  options.homelab.torrents.rpcUsername = lib.mkOption {
    description = ''
      The name of the single RPC login shared by the web interface and remote clients. The importing host sets this;
      its password comes from that host's torrent-rpc secret.
    '';
    type = lib.types.str;
  };

  config = {
    age.secrets.torrent-rpc = {
      file = secrets + "/${config.networking.hostName}/torrent-rpc.age";
      group = "root";
      mode = "0400";
      owner = "root";
    };

    homelab = {
      backup.folders = [
        "${settingsDirectory}/resume"
        "${settingsDirectory}/torrents"
      ];

      proxy.torrent = {
        clientMaxBodySize = "64m";
        logRequestTarget = true;
        port = rpcPort;
      };
    };

    # The generated profile covers the default download directory but not the directory selected for series.
    security.apparmor.includes."local/bin.transmission-daemon" = ''
      ${seriesDirectory}/ rw,
      ${seriesDirectory}/** rw,
    '';

    services.transmission = {
      enable = true;
      credentialsFile = config.age.secrets.torrent-rpc.path;
      openPeerPorts = false;
      openRPCPort = false;
      settings = {
        blocklist-enabled = false;
        dht-enabled = true;
        download-dir = filmsDirectory;
        lpd-enabled = false;
        pex-enabled = true;
        port-forwarding-enabled = false;
        # An empty value overrides curl's proxy environment, so tracker requests cannot be diverted through a proxy inherited by the unit.
        proxy-url = "";
        ratio-limit = 2.0;
        ratio-limit-enabled = true;
        rpc-authentication-required = true;
        rpc-bind-address = "127.0.0.1";
        rpc-enabled = true;
        rpc-host-whitelist = "torrent.${fleet.domain}";
        rpc-host-whitelist-enabled = true;
        rpc-port = rpcPort;
        rpc-username = cfg.rpcUsername;
        rpc-whitelist = "127.0.0.1";
        rpc-whitelist-enabled = true;
      };
      # The phone test decides whether this becomes pkgs.flood-for-transmission; RPC and the nginx route stay unchanged either way.
      webHome = null;
    };

    systemd.services.transmission = {
      # The private root hides paths absent from BindPaths; series is selected per torrent and is not the module's download-dir.
      serviceConfig.BindPaths = [ seriesDirectory ];
      unitConfig.RequiresMountsFor = [ libraryRoot ];
    };

    users.users.transmission.extraGroups = [ "media" ];
  };
}
