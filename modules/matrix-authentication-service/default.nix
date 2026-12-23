{
  config,
  fleet,
  lib,
  secrets,
  ...
}:

let
  clientName = "matrix-authentication-service";
  credentialPath = name: "\${CREDENTIALS_DIRECTORY}/${name}";
  secret = file: {
    inherit file;
    group = "root";
    mode = "0400";
    owner = "root";
  };
  hostSecret = name: secret (secrets + "/${config.networking.hostName}/${name}.age");
  sharedSecret = name: secret (secrets + "/shared/${name}.age");
in
{
  imports = [
    ../nginx-edge
    ../postgresql
    ../restic-backup
  ];

  config = {
    # systemd credentials give the dynamic service user access without making the agenix files readable by it.
    age.secrets = {
      # The sign-in module's declaration takes precedence when both services share a host.
      kanidm-matrix-authentication-service = sharedSecret "kanidm-${clientName}" // {
        group = lib.mkDefault "root";
        owner = lib.mkDefault "root";
      };
      matrix-authentication-encryption = hostSecret "matrix-authentication-encryption";
      matrix-authentication-signing = hostSecret "matrix-authentication-signing";
      matrix-authentication-synapse = sharedSecret "matrix-authentication-synapse";
    };

    environment.systemPackages = [ config.services.matrix-authentication-service.package ];

    homelab = {
      database.databases = [ clientName ];
      proxy.auth = {
        # Only sign-in forms and callbacks cross this site; Matrix media uploads go to Synapse.
        clientMaxBodySize = "1m";
        logRequestTarget = true;
        port = 8083;
      };
    };

    services.matrix-authentication-service = {
      enable = true;
      # The host's database registry owns the role, database and pre-backup dump.
      createDatabase = false;
      credentials = {
        encryption-secret = config.age.secrets.matrix-authentication-encryption.path;
        kanidm-client-secret = config.age.secrets.kanidm-matrix-authentication-service.path;
        signing-key = config.age.secrets.matrix-authentication-signing.path;
        synapse-secret = config.age.secrets.matrix-authentication-synapse.path;
      };
      serviceDependencies = [
        "postgresql.target"
      ]
      ++ lib.optional config.services.matrix-synapse.enable config.services.matrix-synapse.serviceUnit;
      settings = {
        database.uri = "postgresql:///matrix-authentication-service?host=/run/postgresql&user=matrix-authentication-service";
        # Delegated sign-in needs no mail sender.
        email.transport = "blackhole";
        http = {
          listeners = [
            {
              binds = [
                {
                  host = "127.0.0.1";
                  port = 8083;
                }
              ];
              name = "web";
              proxy_protocol = false;
              resources = [
                { name = "discovery"; }
                { name = "human"; }
                { name = "oauth"; }
                { name = "compat"; }
                # MAS's account-management pages use GraphQL; the separate admin API stays unexposed.
                { name = "graphql"; }
                { name = "assets"; }
              ];
            }
            {
              binds = [
                {
                  host = "127.0.0.1";
                  port = 8084;
                }
              ];
              name = "internal";
              proxy_protocol = false;
              resources = [ { name = "health"; } ];
            }
          ];
          public_base = "https://auth.${fleet.domain}/";
        };
        matrix = {
          endpoint = "http://127.0.0.1:8008";
          homeserver = fleet.domain;
          secret_file = credentialPath "synapse-secret";
        };
        # With one upstream provider, disabling passwords also sends users directly to Kanidm.
        passwords.enabled = false;
        secrets = {
          encryption_file = credentialPath "encryption-secret";
          keys = [ { key_file = credentialPath "signing-key"; } ];
        };
        # Metrics and traces stay local rather than gaining optional outbound exporters.
        telemetry = {
          metrics.exporter = "none";
          tracing.exporter = "none";
        };
        upstream_oauth2.providers = [
          {
            # A fresh sign-out must not bounce straight back into Kanidm's still-open session.
            additional_authorization_parameters.prompt = "{% if logged_out %}login{% endif %}";
            claims_imports = {
              displayname = {
                action = "force";
                template = "{{ user.name }}";
              };
              email = {
                action = "force";
                template = "{{ user.email }}";
              };
              localpart = {
                action = "require";
                # Kanidm's unique short name is authoritative, so it may claim the matching existing account.
                on_conflict = "set";
                template = "{{ user.preferred_username }}";
              };
            };
            client_id = clientName;
            client_secret_file = credentialPath "kanidm-client-secret";
            id = fleet.signIn.matrixProviderId;
            id_token_signed_response_alg = "ES256";
            issuer = "https://login.${fleet.domain}/oauth2/openid/${clientName}";
            pkce_method = "always";
            scope = "openid profile email groups";
            # Every attribute is imported as given; there is nothing for the person to choose.
            skip_confirmation = true;
            token_endpoint_auth_method = "client_secret_basic";
          }
        ];
      };
    };
  };
}
