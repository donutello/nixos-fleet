{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.devbox.abroadProxy;

  # The login is put in when the service starts, so it never enters the store.
  settings = pkgs.writeText "abroad-proxy.json" (
    builtins.toJSON {
      dns.servers = [
        {
          detour = "exit";
          server = "1.1.1.1";
          tag = "abroad-dns";
          type = "https";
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
      outbounds = [
        {
          obfs.type = "salamander";
          inherit (cfg) server;
          server_ports = [ "20000:50000" ];
          tag = "exit";
          tls = {
            certificate_public_key_sha256 = [ cfg.publicKeySha256 ];
            enabled = true;
            server_name = "www.google.com";
          };
          type = "hysteria2";
        }
      ];
      route = {
        default_domain_resolver = "abroad-dns";
        final = "exit";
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
    credentialsFile = lib.mkOption {
      type = lib.types.str;
      description = "A login to the VPN exit, as a router has it: VPN_AUTHENTICATION and VPN_OBFUSCATION_PASSWORD assignments.";
    };
    port = lib.mkOption {
      default = 3128;
      type = lib.types.port;
      description = "Where the boxes find the proxy on their host.";
    };
    publicKeySha256 = lib.mkOption {
      type = lib.types.str;
      description = "The base64 SHA-256 of the exit certificate's public key.";
    };
    server = lib.mkOption {
      type = lib.types.str;
      description = "The VPN exit's public address.";
    };
  };

  config = {
    # The tunnel is this program's own: the host's routes stay as they are, and only what asks the proxy goes through it.
    systemd.services.abroad-proxy = {
      after = [ "network-online.target" ];
      description = "Proxy abroad for the boxes, through the VPN";
      # Through the environment, since other users can read a command line.
      script = ''
        login="$CREDENTIALS_DIRECTORY/login"
        AUTHENTICATION="$(sed -n 's/^VPN_AUTHENTICATION=//p' "$login")"
        OBFUSCATION="$(sed -n 's/^VPN_OBFUSCATION_PASSWORD=//p' "$login")"
        export AUTHENTICATION OBFUSCATION
        test -n "$AUTHENTICATION" && test -n "$OBFUSCATION"
        ${lib.getExe pkgs.jq} '.outbounds[0].password = env.AUTHENTICATION | .outbounds[0].obfs.password = env.OBFUSCATION' \
          ${settings} > "$RUNTIME_DIRECTORY/config.json"
        exec ${lib.getExe pkgs.sing-box} run -c "$RUNTIME_DIRECTORY/config.json"
      '';
      serviceConfig = {
        CapabilityBoundingSet = "";
        DynamicUser = true;
        LoadCredential = "login:${cfg.credentialsFile}";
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
          proxy abroad, `curl --proxy "$ABROAD_PROXY" …`. Only then: what goes through it counts against the VPN.
        '')
      ];
    };
  };
}
