{
  config,
  fleet,
  lib,
  secrets,
  ...
}:

{
  age.secrets.remote-desktop-key = {
    file = secrets + "/${config.networking.hostName}/remote-desktop-key.age";
    group = "rustdesk";
    mode = "0400";
    owner = "rustdesk";
  };

  homelab.backup.folders = [ "/var/lib/rustdesk" ];

  networking.firewall = {
    allowedTCPPorts = [
      21115
      21116
      21117
    ];
    allowedUDPPorts = [ 21116 ];
  };

  services.rustdesk-server = {
    enable = true;
    # The module's firewall switch would also open the web-client ports, which are not published here.
    openFirewall = false;
    # "_" makes each daemon read id_ed25519 from its working directory; an unkeyed relay accepts every client.
    relay.extraArgs = [
      "-k"
      "_"
    ];
    signal = {
      extraArgs = [
        "-k"
        "_"
      ];
      # hbbs doesn't start without a relay's name; clients that leave theirs blank are told this one.
      relayHosts = lib.mkDefault [ fleet.domain ];
    };
  };

  systemd = {
    # A missing key must stop both daemons instead of letting them generate a new server identity.
    services = {
      rustdesk-relay.unitConfig.ConditionPathExists = "/var/lib/rustdesk/id_ed25519";
      rustdesk-signal = {
        # hbbs has no switch for its version check; an unusable local proxy keeps that HTTPS request off the network.
        # Drop this when hbbs can disable its own update check.
        serviceConfig.Environment = lib.mkAfter [ "HTTPS_PROXY=http://127.0.0.1:0" ];
        unitConfig.ConditionPathExists = "/var/lib/rustdesk/id_ed25519";
      };
    };
    tmpfiles.rules = [
      "d /var/lib/rustdesk 0750 rustdesk rustdesk -"
      # The daemons look for this fixed name in their shared working directory rather than accepting a key-file path.
      "L+ /var/lib/rustdesk/id_ed25519 - - - - ${config.age.secrets.remote-desktop-key.path}"
    ];
  };
}
