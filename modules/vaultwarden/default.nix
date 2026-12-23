{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  dataDir = "/var/lib/vaultwarden";
  port = 8222;
  vaultHost = "vault.${fleet.domain}";
  cfg = config.homelab.passwords;
  adminRules = lib.concatMapStrings (source: "allow ${source};\n") cfg.adminNetworks;
in
{
  imports = [
    ../restic-backup
    ../postgresql
    ../nginx-edge
  ];

  options.homelab.passwords = {
    adminNetworks = lib.mkOption {
      description = ''
        Networks whose clients may open the password server's admin page. The importing host must list every trusted
        home network and its VPN client range; nginx denies every other source before proxying the request.
      '';
      type = lib.types.nonEmptyListOf lib.types.str;
    };

    mailbox = lib.mkOption {
      description = ''
        Full address of the password server's dedicated service mailbox. It is used as both the SMTP login and the
        sender address; its independent password comes from the host's vault-admin.age secret.
      '';
      type = lib.types.str;
    };
  };

  config = {
    age.secrets.vault-admin = {
      file = secrets + "/${config.networking.hostName}/vault-admin.age";
      group = "root";
      mode = "0400";
      owner = "root";
    };

    homelab = {
      backup.folders = [
        "${dataDir}/attachments"
        "${dataDir}/sends"
      ];
      database.databases = [ "vaultwarden" ];
      proxy.vault = {
        clientMaxBodySize = "600m";
        logRequestTarget = false;
        inherit port;
      };
    };

    services = {
      nginx.virtualHosts.${vaultHost}.locations."/admin" = {
        extraConfig = ''
          ${adminRules}
          deny all;

          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $remote_addr;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Forwarded-Host $host;
          proxy_set_header X-Forwarded-Server $hostname;
          proxy_set_header Forwarded "";
        '';
        proxyPass = "http://127.0.0.1:${toString port}";
        proxyWebsockets = true;
        recommendedProxySettings = false;
      };

      vaultwarden = {
        enable = true;
        config = {
          DOMAIN = "https://${vaultHost}";
          EMERGENCY_ACCESS_ALLOWED = true;
          ENABLE_WEBSOCKET = true;
          ICON_SERVICE = "internal";
          INVITATIONS_ALLOWED = true;
          IP_HEADER = "X-Real-IP";
          # nginx supplies the client address, and its loopback requests are covered by the non-global "local" trust.
          IP_HEADER_TRUSTED_PROXIES = "local";
          # Vaultwarden counts these quotas in KiB; 1048576 makes each per-owner cap 1 GiB.
          ORG_ATTACHMENT_LIMIT = 1048576;
          PUSH_ENABLED = false;
          ROCKET_ADDRESS = "127.0.0.1";
          ROCKET_PORT = port;
          SENDS_ALLOWED = true;
          SIGNUPS_ALLOWED = false;
          SMTP_FROM = cfg.mailbox;
          SMTP_HOST = "mail.${fleet.domain}";
          SMTP_PORT = 465;
          SMTP_SECURITY = "force_tls";
          SMTP_USERNAME = cfg.mailbox;
          USER_ATTACHMENT_LIMIT = 1048576;
          USER_SEND_LIMIT = 1048576;
          WEB_VAULT_ENABLED = true;
        };
        configurePostgres = true;
        dbBackend = "postgresql";
        environmentFile = config.age.secrets.vault-admin.path;
      };
    };

    systemd.services.vaultwarden.preStart = lib.mkBefore ''
      # Saved admin settings override the environment, so each start discards them to restore the declared configuration.
      ${pkgs.coreutils}/bin/rm -f ${dataDir}/config.json
    '';
  };
}
