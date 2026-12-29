{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  loginName = "login.${fleet.domain}";
  loginOrigin = "https://${loginName}";
  certificateDirectory = "/var/lib/acme/${loginName}";
  certificateGroup = "kanidm-tls";
  kanidmPackage = pkgs.kanidm_1_12.withSecretProvisioning;
  kanidmBackupDirectory = "/var/lib/kanidm/backups";
  secretFile = name: secrets + "/${config.networking.hostName}/${name}.age";
  dexOrigin = serviceOrigin "sites-login";
  dexIssuer = "${dexOrigin}/dex";
  serviceOrigin = name: "https://${name}.${fleet.domain}";
  providerName = "kanidm";
  serviceAccountName = "devbox-sites-login-provisioner";
  twoFactorGroup = "two-factor-required";

  homeAssistantClients = lib.listToAttrs (
    map (
      host:
      let
        origin = "https://home-${host}.${fleet.domain}";
      in
      {
        name = "home-assistant-${host}";
        value = {
          displayName = "Home Assistant (${host})";
          originLanding = "${origin}/auth/oidc/welcome";
          public = true;
          redirectUrls = [ "${origin}/auth/oidc/callback" ];
        };
      }
    ) fleet.signIn.homeAssistantHosts
  );

  triliumClients = lib.listToAttrs (
    map (
      person:
      let
        origin = "https://notes-${person}.${fleet.domain}";
      in
      {
        name = "trilium-${person}";
        value = {
          displayName = "Trilium (${person})";
          originLanding = "${origin}/";
          redirectUrls = [ "${origin}/callback" ];
        };
      }
    ) fleet.notebooks.people
  );

  # One client per person for their box's two pages, the browser and the sessions, so each person can be granted and
  # revoked alone.
  browserClients = lib.mapAttrs' (
    person: _:
    let
      name = "browser-${person}";
      origin = serviceOrigin name;
    in
    lib.nameValuePair name {
      displayName = "Agents' browser and sessions (${person})";
      originLanding = "${origin}/";
      redirectUrls = [
        "${origin}/oauth2/callback"
        "${serviceOrigin "sessions-${person}"}/oauth2/callback"
      ];
    }
  ) (fleet.people or { });

  clients = {
    devbox-sites-login = {
      displayName = "Agents' sites login";
      originLanding = "${dexOrigin}/";
      redirectUrls = [ "${dexIssuer}/callback" ];
    };
    forgejo =
      let
        origin = serviceOrigin "git";
      in
      {
        displayName = "Forgejo";
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/user/oauth2/${providerName}/callback" ];
      };
    immich =
      let
        origin = serviceOrigin "photos";
      in
      {
        # Immich reads one word, not groups, and takes no first account that isn't an administrator's.
        claimMaps.immich_role = {
          joinType = "ssv";
          valuesByGroup.immich-admins = [ "admin" ];
        };
        displayName = "Immich";
        originLanding = "${origin}/";
        redirectUrls = [
          "app.immich:///oauth-callback"
          "${origin}/api/oauth/mobile-redirect"
          "${origin}/auth/login"
          "${origin}/user-settings"
        ];
      };
    jellyfin =
      let
        origin = serviceOrigin "media";
      in
      {
        displayName = "Jellyfin";
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/sso/OIDC/Callback/${providerName}" ];
      };
    matrix-authentication-service =
      let
        origin = serviceOrigin "auth";
      in
      {
        displayName = "Matrix";
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/upstream/callback/${fleet.signIn.matrixProviderId}" ];
      };
    nextcloud =
      let
        origin = serviceOrigin "cloud";
      in
      {
        # Nextcloud takes group names as they come, and its own group of administrators has to be called `admin`.
        claimMaps.nextcloud_groups = {
          joinType = "array";
          valuesByGroup = {
            nextcloud-admins = [ "admin" ];
            nextcloud-users = [ "nextcloud-users" ];
          };
        };
        displayName = "Nextcloud";
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/apps/user_oidc/code" ];
      };
    open-webui =
      let
        origin = serviceOrigin "ai";
      in
      {
        displayName = "Open WebUI";
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/oauth/oidc/login/callback" ];
      };
    paperless =
      let
        origin = serviceOrigin "docs";
      in
      {
        displayName = "Paperless";
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/accounts/oidc/${providerName}/login/callback/" ];
      };
    torrent =
      let
        origin = serviceOrigin "torrent";
      in
      {
        displayName = "Torrents";
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/api/auth/oidc/callback" ];
      };
    vikunja =
      let
        origin = serviceOrigin "plans";
      in
      {
        displayName = "Vikunja";
        disablePkce = true;
        originLanding = "${origin}/";
        redirectUrls = [ "${origin}/auth/openid/${providerName}" ];
      };
  }
  // browserClients
  // homeAssistantClients
  // triliumClients;

  confidentialClientNames = builtins.filter (name: !(clients.${name}.public or false)) (
    builtins.attrNames clients
  );

  clientSecrets = lib.listToAttrs (
    map (name: {
      name = "kanidm-${name}";
      value = {
        file = secrets + "/shared/kanidm-${name}.age";
        group = "kanidm";
        mode = "0400";
        owner = "kanidm";
      };
    }) confidentialClientNames
  );

  provisionedGroups =
    lib.listToAttrs (
      lib.concatMap (name: [
        {
          name = "${name}-admins";
          value.overwriteMembers = false;
        }
        {
          name = "${name}-users";
          value.overwriteMembers = false;
        }
      ]) (builtins.attrNames clients)
    )
    // {
      ${twoFactorGroup}.members = map (name: "${name}-admins") (builtins.attrNames clients);
    };

  oauth2Client =
    name: client:
    let
      public = client.public or false;
    in
    {
      inherit (client) displayName originLanding;
      originUrl = client.redirectUrls;
      preferShortUsername = true;
      inherit public;
      scopeMaps."${name}-users" = [
        "email"
        "groups"
        "groups_name"
        "openid"
        "profile"
      ];
    }
    // lib.optionalAttrs (client ? claimMaps) { inherit (client) claimMaps; }
    // lib.optionalAttrs (!public) {
      basicSecretFile = config.age.secrets."kanidm-${name}".path;
    }
    // lib.optionalAttrs (client.disablePkce or false) {
      allowInsecureClientDisablePkce = true;
    };

  accessSetup = pkgs.writeShellApplication {
    name = "kanidm-access-setup";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      kanidmPackage
    ];
    text = ''
      set -euo pipefail

      # Administrative sessions are disposable so no reusable login remains after provisioning.
      session_home="$(mktemp -d)"
      trap 'rm -rf "$session_home"' EXIT
      HOME="$session_home"
      export HOME

      KANIDM_PASSWORD="$(cat "${config.age.secrets.login-idm-admin.path}")" kanidm login --name idm_admin
      # The strictest policy among a person's groups applies, so the admins' has to stand before everyone's is loosened.
      kanidm group account-policy enable "${twoFactorGroup}" --name idm_admin
      kanidm group account-policy credential-type-minimum "${twoFactorGroup}" mfa --name idm_admin
      kanidm group account-policy credential-type-minimum idm_all_persons any --name idm_admin

      # `get` succeeds for an account that doesn't exist, and prints nothing about it.
      if ! kanidm service-account get "${serviceAccountName}" --name idm_admin |
        grep -F "name: ${serviceAccountName}" >/dev/null; then
        kanidm service-account create \
          "${serviceAccountName}" \
          "Agents' sites provisioning" \
          idm_admin \
          --name idm_admin
      fi

      # The onboarding role can create people without gaining general person-modification rights.
      if ! kanidm group get idm_people_on_boarding --name idm_admin |
        grep -F "member: ${serviceAccountName}" >/dev/null; then
        kanidm group add-members idm_people_on_boarding "${serviceAccountName}" --name idm_admin
      fi
    '';
  };
in
{
  imports = [ ../restic-backup ];

  config = {
    age.secrets = {
      login-admin = {
        file = secretFile "login-admin";
        group = "kanidm";
        mode = "0400";
        owner = "kanidm";
      };
      login-idm-admin = {
        file = secretFile "login-idm-admin";
        group = "kanidm";
        mode = "0400";
        owner = "kanidm";
      };
    }
    // clientSecrets;

    assertions = [
      {
        assertion = config.networking.hostName == fleet.signIn.host;
        message = "kanidm must run on the fleet's sign-in host.";
      }
    ];

    homelab.backup.folders = [ kanidmBackupDirectory ];

    security.acme.certs.${loginName} = {
      group = certificateGroup;
      # Kanidm reads the key pair directly and has no certificate reload operation.
      postRun = ''
        ${pkgs.systemd}/bin/systemctl restart kanidm.service
      '';
    };

    services = {
      kanidm = {
        client = {
          enable = true;
          settings = {
            uri = "https://localhost:8443";
            # Loopback administration also works before the public certificate has been issued.
            verify_ca = false;
          };
        };
        package = kanidmPackage;
        provision = {
          enable = true;
          acceptInvalidCerts = true;
          adminPasswordFile = config.age.secrets.login-admin.path;
          # People are created by hand and must not be deleted by a configuration switch.
          autoRemove = false;
          idmAdminPasswordFile = config.age.secrets.login-idm-admin.path;
          instanceUrl = "https://localhost:8443";
          groups = provisionedGroups;
          systems.oauth2 = lib.mapAttrs oauth2Client clients;
        };
        server = {
          enable = true;
          settings = {
            bindaddress = "127.0.0.1:8443";
            domain = loginName;
            http_client_address_info.x-forward-for = [ "127.0.0.1" ];
            online_backup = {
              path = kanidmBackupDirectory;
              # The consistent copy is already on disk when the nightly off-site backup starts.
              schedule = "00 02 * * *";
              versions = 2;
            };
            origin = loginOrigin;
            tls_chain = "${certificateDirectory}/fullchain.pem";
            tls_key = "${certificateDirectory}/key.pem";
          };
        };
      };

      nginx.virtualHosts.${loginName} = {
        enableACME = true;
        forceSSL = true;
        locations."/" = {
          extraConfig = ''
            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $remote_addr;
            proxy_set_header X-Forwarded-For $remote_addr;
            proxy_set_header X-Forwarded-Proto $scheme;
            proxy_set_header X-Forwarded-Host $host;
            proxy_set_header X-Forwarded-Server $hostname;
            proxy_set_header Forwarded "";

            proxy_ssl_server_name on;
            proxy_ssl_name ${loginName};
            proxy_ssl_verify on;
            proxy_ssl_trusted_certificate /etc/ssl/certs/ca-certificates.crt;
            proxy_ssl_verify_depth 3;
          '';
          proxyPass = "https://127.0.0.1:8443";
          proxyWebsockets = true;
          recommendedProxySettings = false;
        };
      };
    };

    systemd.services = {
      kanidm = {
        after = [
          "acme-${loginName}.service"
          "acme-setup.service"
        ];
        wants = [ "acme-setup.service" ];
      };
      kanidm-access-setup = {
        after = [ "kanidm.service" ];
        description = "Set credential policy and provision the sites service account";
        requires = [ "kanidm.service" ];
        serviceConfig = {
          ExecStart = "${accessSetup}/bin/kanidm-access-setup";
          PrivateTmp = true;
          RemainAfterExit = true;
          Type = "oneshot";
        };
        wantedBy = [ "multi-user.target" ];
      };
    };

    users = {
      groups.${certificateGroup} = { };
      users = {
        kanidm.extraGroups = [ certificateGroup ];
        nginx.extraGroups = [ certificateGroup ];
      };
    };
  };
}
