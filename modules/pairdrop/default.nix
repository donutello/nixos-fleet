{
  config,
  fleet,
  lib,
  ...
}:

let
  inherit (config.homelab) fileDrop;
  host = "drop.${fleet.domain}";
  relayPort = 3478;
  relayedPorts = "${toString config.services.coturn.min-port}-${toString config.services.coturn.max-port}";
  # The page hands this to every visitor, so it protects nothing; browsers refuse a relay without one.
  relayLogin = "drop";
in
{
  imports = [ ../nginx-edge ];

  options.homelab.fileDrop = {
    address = lib.mkOption {
      description = "The importing host's own address on its LAN, which the router forwards the relay's port to.";
      type = lib.types.str;
    };
    publicAddress = lib.mkOption {
      description = "The importing host's public address, under which two relayed devices find each other.";
      type = lib.types.str;
    };
  };

  config = {
    homelab.proxy.drop = {
      # PairDrop has no HTTP upload API; browser transfers use WebRTC or the WebSocket fallback.
      clientMaxBodySize = "1m";
      logRequestTarget = true;
      port = config.services.pairdrop.port;
    };

    # Devices that can't reach each other directly meet here. Anybody may ask it to relay, so it relays only between two
    # devices that both came to it: every other address is refused, and nftables keeps it off this host's own services.
    services.coturn = {
      enable = true;
      extraConfig = ''
        user=${relayLogin}:${relayLogin}
        external-ip=${fileDrop.publicAddress}/${fileDrop.address}
        allowed-peer-ip=${fileDrop.publicAddress}
        allowed-peer-ip=${fileDrop.address}
        denied-peer-ip=0.0.0.0-255.255.255.255
        denied-peer-ip=::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff
        no-multicast-peers
        relay-threads=2
      '';
      listening-ips = [ fileDrop.address ];
      listening-port = relayPort;
      lt-cred-mech = true;
      max-port = 49223;
      min-port = 49160;
      no-cli = true;
      no-dtls = true;
      no-tcp-relay = true;
      no-tls = true;
      realm = host;
      relay-ips = [ fileDrop.address ];
    };

    networking = {
      firewall = {
        allowedTCPPorts = [ relayPort ];
        allowedUDPPorts = [ relayPort ];
      };
      nftables.tables.file-drop-relay = {
        content = ''
          chain output {
            type filter hook output priority filter; policy accept;
            meta skuid ${toString config.ids.uids.turnserver} udp sport ${relayedPorts} udp dport != ${relayedPorts} drop
          }
        '';
        family = "inet";
      };
    };

    # Its authors leave published holes open, so the channel refuses it unless it is named here. The one that let a stranger
    # join another home's devices is closed by the proxy, which drops the header it trusted. The others remain: guessing a
    # pairing code, and crashing the service.
    nixpkgs.config.permittedInsecurePackages = [ "pairdrop-1.11.3" ];

    services.pairdrop = {
      enable = true;
      environment = {
        DONATION_BUTTON_ACTIVE = false;
        TWITTER_BUTTON_ACTIVE = false;
        WS_FALLBACK = true;
      };
      port = 8085;
      rtcConfig = {
        iceServers = [
          {
            credential = relayLogin;
            urls = [
              "stun:${host}:${toString relayPort}"
              "turn:${host}:${toString relayPort}?transport=udp"
              "turn:${host}:${toString relayPort}?transport=tcp"
            ];
            username = relayLogin;
          }
        ];
        sdpSemantics = "unified-plan";
      };
    };

    # The module has no listen-address option; this flag keeps direct clients from bypassing the proxy.
    systemd.services.pairdrop.serviceConfig.ExecStart =
      lib.mkForce "${lib.getExe config.services.pairdrop.package} --localhost-only";
  };
}
