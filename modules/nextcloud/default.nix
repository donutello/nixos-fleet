{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  hostName = config.networking.hostName;
  home = "/mnt/bulk/nextcloud";
  cloudHost = "cloud.${fleet.domain}";
  officeHost = "office.${fleet.domain}";
  oidcIssuer = "https://login.${fleet.domain}/oauth2/openid/nextcloud";
  secretFile = "/run/cloud-secrets.json";
  indexMarker = "${home}/.fulltextsearch-indexed";
  apps = pkgs.nextcloud35Packages.apps;

  occServiceConfig = {
    inherit (config.systemd.services.nextcloud-cron.serviceConfig)
      KillMode
      LoadCredential
      User
      ;
  };

  renderCloudSecrets = pkgs.writeShellApplication {
    name = "render-cloud-secrets";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      umask 077
      temporary=${lib.escapeShellArg "${secretFile}.tmp"}

      # Both consumers ignore line-ending whitespace; trimming it here prevents an editor's final newline from changing the signing key.
      jq -n --rawfile jwt ${lib.escapeShellArg config.age.secrets.office-jwt.path} \
        '{onlyoffice: {jwt_secret: ($jwt | sub("[\\r\\n]+$"; ""))}}' > "$temporary"
      mv -- "$temporary" ${lib.escapeShellArg secretFile}
    '';
  };
in
{
  imports = [
    ../nginx-edge
    ../postgresql
    ../restic-backup
  ];

  config = {
    age.secrets = {
      cloud-smtp.file = secrets + "/${hostName}/cloud-smtp.age";
      kanidm-nextcloud.file = secrets + "/shared/kanidm-nextcloud.age";
      office-jwt.file = secrets + "/${hostName}/office-jwt.age";
    };

    homelab = {
      backup.folders = [ home ];
      database.databases = [ "nextcloud" ];
    };

    services = {
      nextcloud = {
        enable = true;
        appstoreEnable = false;
        autoUpdateApps.enable = false;

        config = {
          dbhost = "/run/postgresql";
          dbname = "nextcloud";
          dbtype = "pgsql";
          dbuser = "nextcloud";
        };

        configureRedis = true;
        # The shared database module owns the cluster, role and dump registration.
        database.createLocally = false;

        extraApps = {
          inherit (apps)
            calendar
            collectives
            contacts
            cospend
            ;
          files_fulltextsearch = pkgs.homelab.nextcloud-search-files;
          inherit (apps) forms;
          # pinned: https://github.com/xXRoxXeRXx/integration_immich/releases
          integration_immich = pkgs.fetchNextcloudApp {
            appName = "integration_immich";
            appVersion = "1.9.3";
            hash = "sha256-9Mojzo1HgG327ClS6XCLMtRT+2vqZCVsAhO/BaW0uec=";
            license = "agpl3Plus";
            url = "https://github.com/xXRoxXeRXx/integration_immich/releases/download/v1.9.3/integration_immich.tar.gz";
            # The hash is of the unpacked app.
            unpack = true;
          };
          fulltextsearch = pkgs.homelab.nextcloud-search-platform;
          fulltextsearch_sql = pkgs.homelab.nextcloud-search-postgresql;
          inherit (apps)
            integration_paperless
            mail
            music
            notes
            onlyoffice
            tasks
            user_oidc
            ;
        };

        extraAppsEnable = true;
        inherit home;
        hostName = cloudHost;
        https = true;
        maxUploadSize = "32G";

        notify_push = {
          enable = true;
          # The push daemon must reach its own virtual host without depending on public-address hairpinning.
          bendDomainToLocalhost = true;
        };

        # pinned: https://github.com/nextcloud-releases/server/releases
        package = pkgs.nextcloud35;
        inherit secretFile;
        secrets.mail_smtppassword = config.age.secrets.cloud-smtp.path;

        settings = {
          # The Paperless file action calls the archive on the same server.
          allow_local_remote_servers = true;
          # Background connectivity probes and lookup synchronisation are unnecessary; explicit requests such as federation still work.
          has_internet_connection = false;
          mail_domain = fleet.domain;
          mail_smtpauth = true;
          mail_smtphost = "mail.${fleet.domain}";
          mail_smtpmode = "smtp";
          mail_smtpport = 465;
          mail_smtpsecure = "ssl";
          # This is a UTC hour, so 23 opens the window at 02:00 in a fixed UTC+3 zone.
          maintenance_window_start = 23;
          # Links in mails that background jobs send start with this.
          "overwrite.cli.url" = "https://${cloudHost}";
          updatechecker = false;
          user_oidc = {
            auto_provision = true;
            soft_auto_provision = true;
            use_pkce = "force";
          };
        };
      };

      nginx.virtualHosts.${cloudHost} = {
        enableACME = true;
        forceSSL = true;
      };
    };

    systemd.services = {
      cloud-provisioning = {
        after = [ "nextcloud-setup.service" ];
        description = "Provision Nextcloud sign-in, applications and sharing policy";
        path = [ config.services.nextcloud.occ ];
        requires = [ "nextcloud-setup.service" ];
        script = ''
          set -euo pipefail

          nextcloud-occ app:disable nextcloud_announcements
          nextcloud-occ app:disable survey_client

          nextcloud-occ user_oidc:provider kanidm \
            --clientid nextcloud \
            --clientsecret-file "$CREDENTIALS_DIRECTORY/oidc-secret" \
            --discoveryuri "${oidcIssuer}/.well-known/openid-configuration" \
            --scope "openid email profile" \
            --mapping-uid preferred_username \
            --mapping-display-name name \
            --mapping-email email \
            --mapping-groups nextcloud_groups \
            --unique-uid 0 \
            --group-whitelist-regex '/^(admin|nextcloud-users)$/' \
            --group-restrict-login-to-whitelist 1 \
            --group-provisioning 1
          nextcloud-occ config:app:set --type=string --value=0 user_oidc allow_multiple_user_backends
          nextcloud-occ config:app:set --type=string --value=0 user_oidc store_login_token

          nextcloud-occ config:app:set core shareapi_allow_share_dialog_user_enumeration --value=yes
          nextcloud-occ config:app:set core shareapi_allow_public_upload --value=yes
          nextcloud-occ config:app:set core shareapi_default_expire_date --value=yes
          nextcloud-occ config:app:set core shareapi_expire_after_n_days --value=30

          nextcloud-occ fulltextsearch:configure '{"search_platform":"OCA\\FullTextSearch_SQL\\Platform\\SQLPlatform"}'
          nextcloud-occ config:app:set onlyoffice DocumentServerUrl --value="https://${officeHost}/"
          nextcloud-occ config:app:set onlyoffice customizationForcesave --value=true
          # A key kept in the database would win over the one from config.php.
          nextcloud-occ config:app:delete onlyoffice jwt_secret
        '';
        serviceConfig = occServiceConfig // {
          LoadCredential = occServiceConfig.LoadCredential ++ [
            "oidc-secret:${config.age.secrets.kanidm-nextcloud.path}"
          ];
          RemainAfterExit = true;
          Type = "oneshot";
        };
        wantedBy = [ "multi-user.target" ];
      };

      cloud-search-index = {
        after = [ "cloud-provisioning.service" ];
        description = "Build Nextcloud's initial full-text search index";
        path = [ config.services.nextcloud.occ ];
        requires = [ "cloud-provisioning.service" ];
        script = ''
          if [ ! -e ${lib.escapeShellArg indexMarker} ]; then
            nextcloud-occ fulltextsearch:index -r
            ${pkgs.coreutils}/bin/touch ${lib.escapeShellArg indexMarker}
          fi
        '';
        serviceConfig = occServiceConfig // {
          RemainAfterExit = true;
          Type = "oneshot";
        };
        wantedBy = [ "multi-user.target" ];
      };

      # The connector reads its key from config.php; rendering at runtime keeps it out of the store and process arguments.
      cloud-secrets = {
        description = "Render Nextcloud's runtime secret configuration";
        serviceConfig = {
          ExecStart = "${renderCloudSecrets}/bin/render-cloud-secrets";
          RemainAfterExit = true;
          Type = "oneshot";
        };
      };

      nextcloud-cron = {
        after = [ "cloud-secrets.service" ];
        requires = [ "cloud-secrets.service" ];
      };

      nextcloud-setup = {
        after = [
          "cloud-secrets.service"
          "postgresql-setup.service"
        ];
        requires = [
          "cloud-secrets.service"
          "postgresql-setup.service"
        ];
        unitConfig.RequiresMountsFor = [ "/mnt/bulk" ];
      };

      nextcloud-update-db = {
        after = [ "cloud-secrets.service" ];
        requires = [ "cloud-secrets.service" ];
      };

      phpfpm-nextcloud = {
        after = [ "cloud-secrets.service" ];
        requires = [ "cloud-secrets.service" ];
        unitConfig.RequiresMountsFor = [ "/mnt/bulk" ];
      };
    };
  };
}
