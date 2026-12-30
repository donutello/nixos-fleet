{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.devbox.abroadProxy;

  # The key is put in when the service starts, so it never enters the store.
  settings = pkgs.writeText "abroad-proxy.json" (
    builtins.toJSON {
      dns.servers = [
        {
          detour = "vpn";
          server = cfg.resolver;
          tag = "vpn-dns";
          type = "udp";
        }
      ];
      endpoints = [
        {
          address = [ cfg.address ];
          mtu = 1280;
          peers = [
            {
              address = cfg.server;
              allowed_ips = [ "0.0.0.0/0" ];
              persistent_keepalive_interval = 25;
              port = cfg.serverPort;
              public_key = cfg.serverPublicKey;
            }
          ];
          tag = "vpn";
          type = "wireguard";
        }
      ];
      inbounds = [
        {
          listen = "0.0.0.0";
          listen_port = cfg.port;
          tag = "boxes";
          type = "mixed";
        }
      ];
      log.level = "warn";
      route = {
        default_domain_resolver = "vpn-dns";
        final = "vpn";
        # A box may not reach a private network through the proxy that it can't reach without it.
        rules = [
          { action = "resolve"; }
          {
            action = "reject";
            ip_is_private = true;
          }
        ];
      };
    }
  );
in
{
  options.homelab.devbox.abroadProxy = {
    address = lib.mkOption {
      type = lib.types.str;
      example = "10.0.0.2/32";
      description = "This host's address as a client of the VPN entrance.";
    };
    port = lib.mkOption {
      default = 3128;
      type = lib.types.port;
      description = "Where the boxes find the proxy on their host.";
    };
    privateKeyFile = lib.mkOption {
      type = lib.types.str;
      description = "The client's WireGuard private key, without a newline.";
    };
    resolver = lib.mkOption {
      type = lib.types.str;
      description = "The entrance's address inside the tunnel, which also answers names.";
    };
    server = lib.mkOption {
      type = lib.types.str;
      description = "The VPN entrance's public address.";
    };
    serverPort = lib.mkOption {
      type = lib.types.port;
      description = "The VPN entrance's WireGuard port.";
    };
    serverPublicKey = lib.mkOption {
      type = lib.types.str;
      description = "The VPN entrance's WireGuard public key.";
    };
  };

  config = {
    # The tunnel is this program's own: the host's routes stay as they are, and only what asks the proxy goes through it.
    systemd.services.abroad-proxy = {
      after = [ "network-online.target" ];
      description = "Proxy abroad for the boxes, through the VPN";
      script = ''
        ${lib.getExe pkgs.jq} --rawfile key "$CREDENTIALS_DIRECTORY/key" '.endpoints[0].private_key = $key' \
          ${settings} > "$RUNTIME_DIRECTORY/config.json"
        exec ${lib.getExe pkgs.sing-box} run -c "$RUNTIME_DIRECTORY/config.json"
      '';
      serviceConfig = {
        CapabilityBoundingSet = "";
        DynamicUser = true;
        LoadCredential = "key:${cfg.privateKeyFile}";
        NoNewPrivileges = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        Restart = "always";
        RestartSec = 5;
        RuntimeDirectory = "abroad-proxy";
        UMask = "0077";
      };
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
    };

    homelab.devbox = {
      hostPorts = [ cfg.port ];
      containerModules = [
        (
          { devbox, ... }:
          let
            environment.ABROAD_PROXY = "http://${devbox.hostAddress}:${toString cfg.port}";
          in
          {
            environment.sessionVariables = environment;
            systemd.services = {
              agentq = { inherit environment; };
              devbox-sessions = { inherit environment; };
            };
          }
        )
      ];
      rules = [
        (builtins.toFile "abroad-proxy-rules.md" ''
          # Downloads that stall

          A foreign download that stops partway or times out while the network otherwise works: fetch it again through the
          proxy abroad, `curl --proxy "$ABROAD_PROXY" …`. Only then: what goes through it counts against the VPN's allowance.
        '')
      ];
    };
  };
}
