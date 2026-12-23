{ modules, ... }:

{
  imports = [
    modules.crowdsec
    modules.home-assistant
    modules.immich
    modules.jellyfin
    modules.nextcloud
    modules.nginx-edge
    modules.onlyoffice
    modules.paperless
    modules.postgresql
    modules.restic-backup
    modules.transmission
  ];

  homelab = {
    backup.peer = "desktop";
    database.externalAccess = true;
    media = {
      libraryRoot = "/mnt/bulk/media";
      openSubtitlesSecret = "open-subtitles";
    };
    torrents.rpcUsername = "torrent";
  };
}
