{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  port = 8082;
  webuiOrigin = "https://ai.${fleet.domain}";
  oidcIssuer = "https://login.${fleet.domain}/oauth2/openid/open-webui";

  # Runtime credentials keep both tokens out of the Nix store and available to the dynamic service user.
  openWebui = pkgs.writeShellScriptBin "open-webui" ''
    set -eu

    OPENAI_API_KEY="$(cat "$CREDENTIALS_DIRECTORY/gateway-token")"
    OAUTH_CLIENT_SECRET="$(cat "$CREDENTIALS_DIRECTORY/kanidm-client-secret")"
    export OPENAI_API_KEY OAUTH_CLIENT_SECRET

    if [ -z "$OPENAI_API_KEY" ]; then
      printf '%s\n' 'The AI gateway token is empty' >&2
      exit 1
    fi
    if [ -z "$OAUTH_CLIENT_SECRET" ]; then
      printf '%s\n' 'The Kanidm client secret is empty' >&2
      exit 1
    fi

    exec ${pkgs.open-webui}/bin/open-webui "$@"
  '';
in
{
  imports = [
    ../litellm-gateway
    ../postgresql
  ];

  config = {
    age.secrets.kanidm-open-webui = {
      file = secrets + "/shared/kanidm-open-webui.age";
      # The sign-in module's declaration takes precedence when both services share a host.
      group = lib.mkDefault "root";
      mode = "0400";
      owner = lib.mkDefault "root";
    };

    homelab = {
      # The chat page authenticates to the gateway with the host's own llm-chat secret, as the web README describes.
      aiGateway.hostTokenOwners = [ "chat" ];
      database.databases = [ "open-webui" ];
      proxy.ai = {
        clientMaxBodySize = "0";
        # A response may remain connected for as long as the gateway permits a model answer to stream.
        extraConfig = ''
          proxy_read_timeout 3600s;
        '';
        inherit port;
      };
    };

    services.open-webui = {
      enable = true;
      environment = {
        # No percent sign: systemd would read it as a specifier, drop the line, and the chats would land in a local SQLite file.
        DATABASE_URL = "postgresql+psycopg:///open-webui?host=/run/postgresql";
        ENABLE_CODE_EXECUTION = "False";
        ENABLE_COMMUNITY_SHARING = "False";
        ENABLE_DIRECT_CONNECTIONS = "False";
        ENABLE_LOGIN_FORM = "False";
        ENABLE_OAUTH_ID_TOKEN_COOKIE = "False";
        ENABLE_OAUTH_ROLE_MANAGEMENT = "True";
        ENABLE_OAUTH_SIGNUP = "True";
        ENABLE_OLLAMA_API = "False";
        ENABLE_PASSWORD_AUTH = "False";
        # Database-backed settings must not re-enable routes or features disabled by the configuration.
        ENABLE_PERSISTENT_CONFIG = "False";
        ENABLE_PIP_INSTALL_FRONTMATTER_REQUIREMENTS = "False";
        ENABLE_PLUGINS = "False";
        ENABLE_SIGNUP = "False";
        ENABLE_VERSION_UPDATE_CHECK = "False";
        ENABLE_WEB_SEARCH = "False";
        FORWARDED_ALLOW_IPS = "127.0.0.1";
        JWT_EXPIRES_IN = "4w";
        OAUTH_ADMIN_ROLES = "open-webui-admins";
        OAUTH_ALLOWED_ROLES = "open-webui-users";
        OAUTH_CLIENT_ID = "open-webui";
        OAUTH_CODE_CHALLENGE_METHOD = "S256";
        # Open WebUI adopts existing accounts by their verified mail address, not by their display name.
        OAUTH_MERGE_ACCOUNTS_BY_EMAIL = "True";
        OAUTH_PROVIDER_NAME = "Kanidm";
        OAUTH_ROLES_CLAIM = "groups";
        OAUTH_SCOPES = "openid email profile groups groups_name";
        OAUTH_TOKEN_ENDPOINT_AUTH_METHOD = "client_secret_basic";
        OAUTH_USERNAME_CLAIM = "preferred_username";
        OFFLINE_MODE = "True";
        OPENAI_API_BASE_URL = fleet.inference.main.baseUrl;
        OPENID_PROVIDER_URL = "${oidcIssuer}/.well-known/openid-configuration";
        # The registered callback is an exact URL and must not vary with the request received by nginx.
        OPENID_REDIRECT_URI = "${webuiOrigin}/oauth/oidc/login/callback";
        USER_PERMISSIONS_FEATURES_CODE_INTERPRETER = "False";
        USER_PERMISSIONS_FEATURES_WEB_SEARCH = "False";
        WEBUI_SESSION_COOKIE_SECURE = "True";
        WEBUI_URL = webuiOrigin;
      };
      host = "127.0.0.1";
      package = openWebui;
      inherit port;
    };

    systemd.services.open-webui = {
      after = [ "postgresql-setup.service" ];
      requires = [ "postgresql-setup.service" ];
      serviceConfig.LoadCredential = [
        "gateway-token:${config.age.secrets.llm-chat.path}"
        "kanidm-client-secret:${config.age.secrets.kanidm-open-webui.path}"
      ];
    };
  };
}
