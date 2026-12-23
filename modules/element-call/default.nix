{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  apiPort = 7880;
  tokenPort = 8095;
  livekitUrl = "wss://livekit.${fleet.domain}";
  elementCallConfig = pkgs.writeText "element-call-config.json" (
    builtins.toJSON {
      default_server_config."m.homeserver" = {
        base_url = "https://matrix.${fleet.domain}";
        server_name = fleet.domain;
      };
    }
  );
in
{
  imports = [ ../matrix-synapse ];

  options.homelab.calls.publicAddress = lib.mkOption {
    description = "The importing host's public address, advertised to call participants without external address discovery.";
    type = lib.types.str;
  };

  config = {
    age.secrets = {
      call-api.file = secrets + "/${config.networking.hostName}/call-api.age";
      call-registration = {
        file = secrets + "/${config.networking.hostName}/call-registration.age";
        group = "matrix-synapse";
        mode = "0400";
        owner = "matrix-synapse";
      };
    };

    homelab.proxy = {
      livekit = {
        clientMaxBodySize = "1m";
        logRequestTarget = true;
        port = apiPort;
      };
      livekit-jwt = {
        clientMaxBodySize = "1m";
        logRequestTarget = true;
        port = tokenPort;
      };
    };

    networking.firewall = {
      allowedTCPPorts = [ 7881 ];
      allowedUDPPorts = [ 7882 ];
    };

    services = {
      livekit = {
        enable = true;
        keyFile = config.age.secrets.call-api.path;
        settings = {
          bind_addresses = [ "127.0.0.1" ];
          port = apiPort;
          # Only the token service may create rooms, after its origin and membership checks.
          room.auto_create = false;
          rtc = {
            # A configured address keeps the server from asking an external service for its public address.
            node_ip = config.homelab.calls.publicAddress;
            # Zero bounds select the fixed UDP port instead of the module's ephemeral range.
            port_range_end = lib.mkForce 0;
            port_range_start = lib.mkForce 0;
            tcp_port = 7881;
            udp_port = 7882;
            use_external_ip = false;
          };
        };
      };

      lk-jwt-service = {
        enable = true;
        keyFile = config.age.secrets.call-api.path;
        inherit livekitUrl;
        port = tokenPort;
      };

      matrix-synapse.settings = {
        app_service_config_files = [ config.age.secrets.call-registration.path ];
        experimental_features = {
          # The pinned call client still discovers transports through the unstable endpoint.
          msc4143_enabled = true;
          msc4502_enabled = true;
          msc4512_enabled = true;
        };
        matrix_rtc.transports = [
          {
            type = "m.livekit";
            url = livekitUrl;
          }
          {
            livekit_service_url = "https://livekit-jwt.${fleet.domain}";
            type = "livekit";
          }
        ];
      };

      nginx.virtualHosts."call.${fleet.domain}" = {
        enableACME = true;
        forceSSL = true;
        locations = {
          "= /config.json".alias = elementCallConfig;
          "/".tryFiles = "$uri /index.html";
        };
        root = pkgs.element-call;
      };
    };

    systemd.services.lk-jwt-service = {
      environment = {
        LIVEKIT_AS_REGISTRATION_FILE = "/run/credentials/lk-jwt-service.service/call-registration";
        LIVEKIT_FULL_ACCESS_HOMESERVERS = fleet.domain;
        LIVEKIT_HS_SERVER_NAME = fleet.domain;
        LIVEKIT_JWT_BIND = lib.mkForce "127.0.0.1:${toString tokenPort}";
      };
      serviceConfig.LoadCredential = [
        "call-registration:${config.age.secrets.call-registration.path}"
      ];
    };
  };
}
