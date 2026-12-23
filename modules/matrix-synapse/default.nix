{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  homeserverPort = 8008;
  matrixHost = "matrix.${fleet.domain}";
  authenticationIssuer = "https://auth.${fleet.domain}/";
  authenticationMetadata = {
    account = "${authenticationIssuer}account";
    issuer = authenticationIssuer;
  };
  publicAddressRanges = map (address: "${address}/32") (
    lib.attrValues (fleet.publicAddresses or { })
  );

  # Assigning the blacklist replaces the module's defaults. Public addresses can hairpin through a router into the
  # same internal services that the private ranges protect.
  urlPreviewBlacklist = [
    "10.0.0.0/8"
    "100.64.0.0/10"
    "127.0.0.0/8"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.0.0.0/24"
    "192.0.2.0/24"
    "192.88.99.0/24"
    "192.168.0.0/16"
    "198.18.0.0/15"
    "198.51.100.0/24"
    "2001:db8::/32"
    "203.0.113.0/24"
    "224.0.0.0/4"
    "::1/128"
    "fc00::/7"
    "fe80::/10"
    "fec0::/10"
    "ff00::/8"
  ]
  ++ publicAddressRanges;

  # Replace the packaged sample's hosted identity, integration and call endpoints so the client has no external fallback.
  # Element discovers delegated authentication from the homeserver, so native OIDC needs neither a feature flag nor a
  # statically configured client ID.
  chatClient = pkgs.element-web.override {
    conf = {
      default_server_config = {
        "m.authentication" = authenticationMetadata;
        "m.homeserver" = {
          base_url = "https://${matrixHost}";
          server_name = fleet.domain;
        };
        "m.identity_server".base_url = "";
        "org.matrix.msc2965.authentication" = authenticationMetadata;
      };
      disable_custom_urls = true;
      disable_guests = true;
      element_call = {
        brand = "Element Call";
        disable = false;
        use_exclusively = true;
      };
      integrations_rest_url = null;
      integrations_ui_url = null;
      integrations_widgets_urls = null;
      jitsi.preferred_domain = "";
      room_directory.servers = [ fleet.domain ];
    };
  };

  # Publish both delegated-authentication names while Matrix clients are split between the stable and MSC spellings.
  wellKnownClient = builtins.toJSON {
    "m.authentication" = authenticationMetadata;
    "m.homeserver".base_url = "https://${matrixHost}";
    "org.matrix.msc2965.authentication" = authenticationMetadata;
    "org.matrix.msc4143.rtc_foci" = [
      {
        livekit_service_url = "https://livekit-jwt.${fleet.domain}";
        type = "livekit";
      }
    ];
  };
  wellKnownServer = builtins.toJSON {
    "m.server" = "${matrixHost}:443";
  };
in
{
  imports = [
    ../matrix-authentication-service
    ../nginx-edge
    ../postgresql
    ../restic-backup
  ];

  config = {
    # MAS and Synapse read the same shared value through separate agenix declarations because their service users differ.
    age.secrets.matrix-synapse-authentication = {
      file = secrets + "/shared/matrix-authentication-synapse.age";
      group = "matrix-synapse";
      mode = "0400";
      owner = "matrix-synapse";
    };

    homelab = {
      backup.folders = [
        config.services.matrix-synapse.settings.signing_key_path
        config.services.matrix-synapse.settings.media_store_path
      ];
      database.databases = [ "matrix-synapse" ];
      proxy.matrix = {
        clientMaxBodySize = "32G";
        logRequestTarget = true;
        port = homeserverPort;
      };
    };

    services = {
      matrix-synapse = {
        enable = true;
        settings = {
          allow_guest_access = false;
          database = {
            args = {
              database = "matrix-synapse";
              user = "matrix-synapse";
            };
            name = "psycopg2";
          };
          enable_metrics = false;
          enable_registration = false;
          enable_room_list_search = true;
          federation_verify_certificates = true;
          limit_profile_requests_to_users_who_share_rooms = false;
          listeners = [
            {
              bind_addresses = [
                "127.0.0.1"
                "::1"
              ];
              port = homeserverPort;
              resources = [
                {
                  compress = false;
                  names = [
                    "client"
                    "federation"
                  ];
                }
              ];
              tls = false;
              type = "http";
              x_forwarded = true;
            }
          ];
          matrix_authentication_service = {
            enabled = true;
            endpoint = "http://127.0.0.1:8083/";
            secret_path = config.age.secrets.matrix-synapse-authentication.path;
          };
          max_upload_size = "32G";
          password_config.enabled = false;
          public_baseurl = "https://${matrixHost}/";
          report_stats = false;
          # Without a rule nobody may list a room.
          room_list_publication_rules = [
            {
              action = "allow";
              user_id = "@*:${fleet.domain}";
            }
          ];
          server_name = fleet.domain;
          trusted_key_servers = [ ];
          url_preview_enabled = true;
          url_preview_ip_range_blacklist = urlPreviewBlacklist;
          user_directory.search_all_users = true;
        };
      };

      nginx.virtualHosts = {
        "chat.${fleet.domain}" = {
          enableACME = true;
          forceSSL = true;
          root = chatClient;
        };

        ${fleet.domain} = {
          enableACME = true;
          forceSSL = true;
          locations = {
            "= /.well-known/matrix/client" = {
              extraConfig = ''
                add_header Access-Control-Allow-Origin "*" always;
                default_type application/json;
              '';
              return = "200 '${wellKnownClient}'";
            };
            "= /.well-known/matrix/server" = {
              extraConfig = ''
                default_type application/json;
              '';
              return = "200 '${wellKnownServer}'";
            };
          };
        };

        ${matrixHost} = {
          locations = {
            # The admin API shares Synapse's loopback listener; only the public proxy needs to refuse it.
            "/_synapse/admin".return = 404;
            # Synapse leaves these to the authentication service, for apps that don't sign in through it themselves.
            "~ ^/_matrix/client/[^/]+/(login|logout|refresh)".proxyPass = "http://127.0.0.1:8083";
          };
        };
      };
    };
  };
}
