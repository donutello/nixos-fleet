{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.forgejo;
  port = 3000;
  clientName = "forgejo";
  authSourceName = "kanidm";
  discoveryUrl = "https://login.${fleet.domain}/oauth2/openid/${clientName}/.well-known/openid-configuration";

  authSetup = pkgs.writeShellApplication {
    name = "forgejo-sign-in";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
    ];
    text = ''
      client_secret="$(cat "$CREDENTIALS_DIRECTORY/kanidm-forgejo")"

      forgejo_cli() {
        ${lib.getExe cfg.package} \
          --work-path ${lib.escapeShellArg cfg.stateDir} \
          --config ${lib.escapeShellArg "${cfg.customDir}/conf/app.ini"} \
          "$@"
      }

      common_arguments=(
        --name ${authSourceName}
        --provider openidConnect
        --key ${clientName}
        --secret "$client_secret"
        --auto-discover-url ${lib.escapeShellArg discoveryUrl}
        --scopes openid
        --scopes profile
        --scopes email
        --scopes groups_name
        --required-claim-name groups
        --required-claim-value forgejo-users
        --group-claim-name groups
        --admin-group forgejo-admins
      )

      source_id="$(forgejo_cli admin auth list | awk -F '\t' '$2 == "kanidm" { print $1 }')"

      if [ -z "$source_id" ]; then
        forgejo_cli admin auth add-oauth "''${common_arguments[@]}" --skip-local-2fa
      else
        # Updating in place preserves the source identity used by existing account links; the update command cannot change its local-2FA bypass.
        forgejo_cli admin auth update-oauth --id "$source_id" "''${common_arguments[@]}"
      fi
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
    # The Kanidm module declares the `kanidm-forgejo` secret; systemd copies it to this service's credential
    # directory as root, so the file's owner need not be Forgejo's own user.
    homelab = {
      backup.folders = [ cfg.stateDir ];
      database.databases = [ cfg.database.name ];
      proxy.git = {
        # Git pushes and LFS objects can be arbitrarily large, so the proxy does not impose a second limit.
        clientMaxBodySize = "0";
        logRequestTarget = true;
        inherit port;
      };
    };

    services.forgejo = {
      enable = true;

      database = {
        createDatabase = false;
        socket = "/run/postgresql";
        type = "postgres";
      };

      lfs.enable = true;

      # The module defaults to the long-term package; the forge follows the current release and upgrades from backed-up state.
      package = pkgs.forgejo;

      settings = {
        actions.ENABLED = true;
        # the section name contains a dot; as a nested path the ini freeform reads it as a table inside [cron].
        "cron.update_checker".ENABLED = false;
        federation.ENABLED = false;
        mailer.ENABLED = false;
        mirror.ENABLED = false;
        oauth2_client = {
          ACCOUNT_LINKING = "auto";
          ENABLE_AUTO_REGISTRATION = true;
          USERNAME = "preferred_username";
        };
        openid = {
          ENABLE_OPENID_SIGNIN = false;
          ENABLE_OPENID_SIGNUP = false;
        };
        picture.ENABLE_FEDERATED_AVATAR = false;
        repository = {
          DEFAULT_PRIVATE = "private";
          DEFAULT_PUSH_CREATE_PRIVATE = true;
          # The only way to make a repository with a token that can't delete one.
          ENABLE_PUSH_CREATE_USER = true;
        };
        security = {
          REVERSE_PROXY_LIMIT = 1;
          REVERSE_PROXY_TRUSTED_PROXIES = "127.0.0.0/8,::1/128";
        };
        server = {
          DISABLE_SSH = false;
          DOMAIN = "git.${fleet.domain}";
          HTTP_ADDR = "127.0.0.1";
          HTTP_PORT = port;
          # Offline operation also keeps avatars local instead of consulting external avatar services.
          OFFLINE_MODE = true;
          ROOT_URL = "https://git.${fleet.domain}/";
          START_SSH_SERVER = false;
        };
        service = {
          ALLOW_ONLY_EXTERNAL_REGISTRATION = true;
          DISABLE_REGISTRATION = true;
          ENABLE_BASIC_AUTHENTICATION = false;
          ENABLE_INTERNAL_SIGNIN = false;
        };
        session.COOKIE_SECURE = true;
      };
    };

    systemd.services.forgejo-sign-in = {
      # Without a network the sign-in host's name doesn't resolve yet, and the first try alerts.
      after = [
        "forgejo.service"
        "network-online.target"
      ];
      description = "Provision Forgejo's Kanidm sign-in source";
      environment = {
        FORGEJO_CUSTOM = cfg.customDir;
        FORGEJO_WORK_DIR = cfg.stateDir;
        HOME = cfg.stateDir;
      };
      requires = [ "forgejo.service" ];
      restartTriggers = [ config.age.secrets.kanidm-forgejo.file ];
      # The sign-in host's answer is needed, and after a power cut it can take minutes to give one.
      startLimitBurst = 20;
      startLimitIntervalSec = 900;
      serviceConfig = {
        ExecStart = "${authSetup}/bin/forgejo-sign-in";
        Group = cfg.group;
        LoadCredential = [ "kanidm-forgejo:${config.age.secrets.kanidm-forgejo.path}" ];
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 30;
        Type = "oneshot";
        User = cfg.user;
      };
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
    };
  };
}
