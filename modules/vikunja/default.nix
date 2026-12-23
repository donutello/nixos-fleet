{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  port = 3456;
  hostname = "plans.${fleet.domain}";
  openIdIssuer = "https://login.${fleet.domain}/oauth2/openid/vikunja";
  attachmentsPath = "/var/lib/vikunja/files";

  # Vikunja cannot read an OpenID provider secret from a file, so export it at start instead of copying it into generated YAML.
  startVikunja = pkgs.writeShellScript "start-vikunja" ''
    set -eu
    VIKUNJA_AUTH_OPENID_PROVIDERS_KANIDM_CLIENTSECRET="$(${pkgs.coreutils}/bin/cat "$CREDENTIALS_DIRECTORY/kanidm-vikunja")"
    export VIKUNJA_AUTH_OPENID_PROVIDERS_KANIDM_CLIENTSECRET
    exec ${config.services.vikunja.package}/bin/vikunja
  '';
in
{
  imports = [
    ../postgresql
    ../restic-backup
  ];

  options.homelab.vikunja.mailbox = lib.mkOption {
    description = ''
      Full address of the planner's dedicated service mailbox. It is used as both the SMTP login and the sender
      address. Its independent password is the VIKUNJA_MAILER_PASSWORD assignment in the host's vikunja-smtp.age
      secret.
    '';
    type = lib.types.str;
  };

  config = {
    age.secrets = {
      # The sign-in module supplies ownership when both services share a host; agenix's root-only defaults apply otherwise.
      kanidm-vikunja.file = secrets + "/shared/kanidm-vikunja.age";
      vikunja-session = {
        file = secrets + "/${config.networking.hostName}/vikunja-session.age";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      vikunja-smtp = {
        file = secrets + "/${config.networking.hostName}/vikunja-smtp.age";
        group = "root";
        mode = "0400";
        owner = "root";
      };
    };

    homelab = {
      backup.folders = [ attachmentsPath ];
      database.databases = [ "vikunja" ];
      proxy.plans = {
        clientMaxBodySize = "20m";
        inherit port;
      };
    };

    services.vikunja = {
      enable = true;
      address = "127.0.0.1";
      database = {
        type = "postgres";
        database = "vikunja";
        host = "/run/postgresql";
        user = "vikunja";
      };
      environmentFiles = [
        config.age.secrets.vikunja-session.path
        config.age.secrets.vikunja-smtp.path
      ];
      frontendHostname = hostname;
      frontendScheme = "https";
      inherit port;
      settings = {
        auth = {
          local.enabled = false;
          openid = {
            enabled = true;
            providers.kanidm = {
              authurl = openIdIssuer;
              clientid = "vikunja";
              name = "Kanidm";
              scope = "openid email profile groups";
              # Short names are unique and issued by an administrator, so name matching can safely adopt an existing account and its data.
              usernamefallback = true;
            };
          };
        };
        backgrounds.providers.unsplash.enabled = false;
        defaultsettings = {
          avatar_provider = "initials";
          email_reminders_enabled = true;
        };
        files.maxsize = "20MB";
        mailer = {
          enabled = true;
          authtype = "plain";
          forcessl = true;
          fromemail = config.homelab.vikunja.mailbox;
          host = "mail.${fleet.domain}";
          port = 465;
          username = config.homelab.vikunja.mailbox;
        };
        migration = {
          microsofttodo.enable = false;
          todoist.enable = false;
          trello.enable = false;
        };
        sentry = {
          enabled = false;
          frontendenabled = false;
        };
        service = {
          enablecaldav = true;
          enableemailreminders = true;
          enableregistration = false;
        };
        webhooks.enabled = false;
      };
    };

    systemd.services.vikunja.serviceConfig = {
      ExecStart = lib.mkForce startVikunja;
      LoadCredential = [
        "kanidm-vikunja:${config.age.secrets.kanidm-vikunja.path}"
      ];
    };
  };
}
