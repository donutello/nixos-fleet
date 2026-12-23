{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.services.paperless;
  oidcEnvironmentFile = "/run/paperless-oidc/environment";
  oidcEnvironmentGenerator = pkgs.writeShellScript "paperless-oidc-environment" ''
    set -euo pipefail

    secret="$(${pkgs.coreutils}/bin/cat ${config.age.secrets.kanidm-paperless.path})"
    providers="$(${pkgs.jq}/bin/jq -cn --arg secret "$secret" '
      {
        openid_connect: {
          APPS: [
            {
              provider_id: "kanidm",
              name: "Kanidm",
              client_id: "paperless",
              secret: $secret,
              settings: {
                fetch_userinfo: true,
                oauth_pkce_enabled: true,
                server_url: "https://login.${fleet.domain}/oauth2/openid/paperless"
              }
            }
          ],
          SCOPE: [
            "email",
            "groups_name",
            "openid",
            "profile"
          ]
        }
      } | tojson
    ')"

    # JSON encoding doubles as EnvironmentFile and shell quoting; paperless-manage sources this file.
    ${pkgs.coreutils}/bin/printf 'PAPERLESS_SOCIALACCOUNT_PROVIDERS=%s\n' "$providers" > ${oidcEnvironmentFile}
  '';
  paperlessUnits = [
    "paperless-consumer.service"
    "paperless-exporter.service"
    "paperless-scheduler.service"
    "paperless-secret-key.service"
    "paperless-task-queue.service"
    "paperless-web.service"
  ];
in
{
  imports = [
    ../postgresql
    ../restic-backup
  ];

  config = {
    age.secrets.kanidm-paperless = {
      file = secrets + "/shared/kanidm-paperless.age";
      # The sign-in module's declaration takes precedence when both services share a host.
      group = lib.mkDefault "root";
      mode = "0400";
      owner = lib.mkDefault "root";
    };

    homelab = {
      backup = {
        # The export lives below the data directory, so this carries the documents, index, generated key and export together.
        folders = [ cfg.dataDir ];
        # The unit isn't a oneshot, so a plain `start` returns at once; --wait also passes its failure on.
        preBackup = ''
          ${pkgs.systemd}/bin/systemctl start --wait paperless-exporter.service
        '';
      };

      database.databases = [ "paperless" ];

      proxy.docs = {
        clientMaxBodySize = "1g";
        # Local credentials remain available to host administration without becoming a second API login.
        extraConfig = ''
          if ($http_authorization ~* "^Basic ") {
            return 404;
          }
        '';
        inherit (cfg) port;
      };
    };

    services = {
      nginx.virtualHosts.${cfg.domain}.locations = {
        "= /admin".return = 404;
        "/admin/".return = 404;
        "= /api/token".return = 404;
        "/api/token/".return = 404;
      };

      paperless = {
        enable = true;
        address = "127.0.0.1";
        database.createLocally = false;
        domain = "docs.${fleet.domain}";
        environmentFile = oidcEnvironmentFile;
        exporter = {
          enable = true;
          # The backup sender owns the nightly schedule, keeping the export ahead of its database dump and snapshot.
          onCalendar = null;
        };
        settings = {
          PAPERLESS_ACCOUNT_ALLOW_SIGNUPS = false;
          PAPERLESS_ACCOUNT_EMAIL_VERIFICATION = "none";
          PAPERLESS_APPS = "allauth.socialaccount.providers.openid_connect";
          PAPERLESS_DBHOST = "/run/postgresql";
          PAPERLESS_DBNAME = "paperless";
          PAPERLESS_DBUSER = "paperless";
          PAPERLESS_DISABLE_REGULAR_LOGIN = true;
          PAPERLESS_EMAIL_TASK_CRON = "disable";
          PAPERLESS_ENABLE_UPDATE_CHECK = false;
          PAPERLESS_OCR_LANGUAGE = "rus+eng";
          PAPERLESS_PROXY_SSL_HEADER = [
            "HTTP_X_FORWARDED_PROTO"
            "https"
          ];
          PAPERLESS_REDIRECT_LOGIN_TO_SSO = true;
          PAPERLESS_SOCIALACCOUNT_ALLOW_SIGNUPS = true;
          PAPERLESS_SOCIAL_ACCOUNT_SYNC_GROUPS = true;
          PAPERLESS_SOCIAL_ACCOUNT_SYNC_GROUPS_CLAIM = "groups";
          PAPERLESS_SOCIAL_ACCOUNT_SYNC_SUPERUSER_GROUP = "paperless-admins";
          PAPERLESS_SOCIAL_AUTO_SIGNUP = true;
          PAPERLESS_TRUSTED_PROXIES = "127.0.0.1";
        };
      };
    };

    systemd.services = {
      paperless-consumer.enable = false;

      paperless-oidc-environment = {
        before = paperlessUnits;
        requiredBy = paperlessUnits;
        serviceConfig = {
          ExecStart = oidcEnvironmentGenerator;
          Group = "paperless";
          RemainAfterExit = true;
          RuntimeDirectory = "paperless-oidc";
          RuntimeDirectoryMode = "0750";
          Type = "oneshot";
          UMask = "0027";
        };
      };

      paperless-scheduler = {
        after = [ "postgresql.target" ];
        requires = [ "postgresql.target" ];
        # The scheduler otherwise pulls the directory consumer back in; web and API ingestion do not need that unit.
        wants = lib.mkForce [
          "paperless-task-queue.service"
          "paperless-web.service"
        ];
      };
    };
  };
}
