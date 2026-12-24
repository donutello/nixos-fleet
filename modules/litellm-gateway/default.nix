{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.aiGateway;
  gatewayAlias = "ai-${config.networking.hostName}";
  tokenSecretFiles =
    lib.genAttrs (lib.attrNames fleet.people) (owner: secrets + "/shared/llm-${owner}.age")
    // lib.genAttrs cfg.sharedTokenOwners (owner: secrets + "/shared/llm-${owner}.age")
    // lib.genAttrs cfg.hostTokenOwners (
      owner: secrets + "/${config.networking.hostName}/llm-${owner}.age"
    );
  modelList = lib.mapAttrsToList (
    name: route:
    {
      litellm_params = {
        api_base = route.apiBase;
        model = "openai/${route.model}";
      }
      // lib.optionalAttrs (route.apiKeyEnvironment != null) {
        api_key = "os.environ/${route.apiKeyEnvironment}";
      };
      model_name = name;
    }
    // lib.optionalAttrs (route.mode != null || route.supportedEndpoints != [ ]) {
      model_info =
        lib.optionalAttrs (route.mode != null) { inherit (route) mode; }
        // lib.optionalAttrs (route.supportedEndpoints != [ ]) {
          supported_endpoints = route.supportedEndpoints;
        };
    }
  ) cfg.models;
  # E231: Nix writes the list of owners without spaces.
  authenticator = pkgs.writers.writePython3Bin "ai-gateway-auth" { flakeIgnore = [ "E231" ]; } ''
    import hmac
    import http.server
    import os
    import socketserver
    from pathlib import Path

    OWNERS = ${builtins.toJSON (lib.attrNames tokenSecretFiles)}


    def load_tokens() -> dict[str, bytes]:
        directory = Path(os.environ["CREDENTIALS_DIRECTORY"])
        tokens = {}
        for owner in OWNERS:
            value = (directory / owner).read_bytes().rstrip(b"\r\n")
            if not value or b"\n" in value or b"\r" in value:
                raise RuntimeError(f"Token for {owner} must be one non-empty line")
            tokens[owner] = b"Bearer " + value
        if len(set(tokens.values())) != len(tokens):
            raise RuntimeError("Gateway tokens must be distinct")
        return tokens


    TOKENS = load_tokens()


    class AuthHandler(http.server.BaseHTTPRequestHandler):
        def authenticate(self) -> None:
            supplied = self.headers.get("Authorization", "").encode("utf-8")
            matched_owner = None
            for owner, expected in TOKENS.items():
                if hmac.compare_digest(supplied, expected):
                    matched_owner = owner

            if matched_owner is None:
                self.send_response(401)
                self.send_header("Content-Length", "0")
                self.send_header(
                    "WWW-Authenticate", 'Bearer realm="ai-gateway"'
                )
                self.end_headers()
                return

            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.send_header("X-Token-Owner", matched_owner)
            self.end_headers()

        do_DELETE = authenticate
        do_GET = authenticate
        do_HEAD = authenticate
        do_OPTIONS = authenticate
        do_PATCH = authenticate
        do_POST = authenticate
        do_PUT = authenticate

        def log_message(self, _format: str, *_args: object) -> None:
            pass


    class ThreadingAuthServer(
        socketserver.ThreadingMixIn, socketserver.UnixStreamServer
    ):
        daemon_threads = True


    def main() -> None:
        with ThreadingAuthServer(
            "/run/ai-gateway/auth.sock", AuthHandler
        ) as server:
            server.serve_forever()


    if __name__ == "__main__":
        main()
  '';

  guard = ''
    # Loopback upstreams have no authentication of their own, so every route passes this gate first.
    auth_request /ai-gateway-auth;
    auth_request_set $ai_gateway_owner $upstream_http_x_token_owner;

    # The edge has established the caller's identity; upstreams never receive a revocable gateway credential.
    proxy_set_header Authorization "";
    proxy_set_header X-Token-Owner $ai_gateway_owner;

    # Streamed chunks must not wait for a complete response, and a slow answer may run for an hour.
    proxy_buffering off;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
  '';
in
{
  imports = [ ../nginx-edge ];

  options.homelab.aiGateway = {
    guard = lib.mkOption {
      description = "The nginx lines that check a caller's token, for a location that leads past LiteLLM.";
      readOnly = true;
      type = lib.types.lines;
    };
    hostTokenOwners = lib.mkOption {
      default = [ ];
      description = "Additional bearer-token owners whose secrets are this host's llm-<owner>.age files. People in fleet.people need no entry here.";
      type = lib.types.listOf (lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*");
    };
    models = lib.mkOption {
      default = { };
      description = "Declarative model aliases. Each model module registers its own upstream; the gateway imports no model implementation.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            apiBase = lib.mkOption {
              description = "The upstream's OpenAI-compatible API base, including its /v1 postfix where the upstream uses that layout.";
              type = lib.types.str;
            };
            apiKeyEnvironment = lib.mkOption {
              default = null;
              description = "An optional environment variable holding the upstream API key. The registering module supplies it through a runtime environment file, never through services.litellm.environment.";
              type = lib.types.nullOr (lib.types.strMatching "[A-Z][A-Z0-9_]*");
            };
            model = lib.mkOption {
              description = "The model identifier expected by the upstream, without a gateway provider prefix.";
              type = lib.types.str;
            };
            mode = lib.mkOption {
              default = null;
              description = "The upstream route mode where one is required, such as audio_transcription or image_generation; chat and embeddings normally leave this null.";
              type = lib.types.nullOr lib.types.str;
            };
            supportedEndpoints = lib.mkOption {
              default = [ ];
              description = "Native endpoint paths the upstream serves itself, such as /v1/responses. An empty list adds no endpoint declaration.";
              type = lib.types.listOf lib.types.str;
            };
          };
        }
      );
    };
    sharedTokenOwners = lib.mkOption {
      default = [ ];
      description = "Additional bearer-token owners whose secrets are shared/llm-<owner>.age files. Set the same owners on every gateway that accepts their tokens.";
      type = lib.types.listOf (lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*");
    };
  };

  config = {
    # Routes that go past LiteLLM to a model server directly, behind the same check of the caller's token.
    homelab.aiGateway.guard = guard;

    age.secrets = lib.mapAttrs' (
      owner: file: lib.nameValuePair "llm-${owner}" { inherit file; }
    ) tokenSecretFiles;

    homelab.proxy.${gatewayAlias} = {
      # Inline audio and images must not meet an arbitrary edge ceiling before their route can apply its own limits.
      clientMaxBodySize = "0";
      extraConfig = guard;
      logRequestTarget = false;
      # A model whose places are shared out puts its gate in front.
      port = lib.mkDefault config.services.litellm.port;
      tokenOwnerVariable = "$ai_gateway_owner";
    };

    services = {
      litellm = {
        enable = true;
        # Packaged metadata is sufficient, and neither documentation nor an administrative UI belongs on the public gateway.
        environment = {
          DISABLE_ADMIN_UI = "True";
          LITELLM_LOCAL_MODEL_COST_MAP = "true";
          LITELLM_TELEMETRY_DISABLED = "true";
          # Claude's message format reaches a model as a chat: not every model server reads the Responses format LiteLLM would send.
          LITELLM_USE_CHAT_COMPLETIONS_URL_FOR_ANTHROPIC_MESSAGES = "true";
          # A caller's media URL must not turn into a server-side fetch; inline media still passes through.
          MAX_IMAGE_URL_DOWNLOAD_SIZE_MB = "0";
          NO_DOCS = "True";
          NO_OPENAPI = "True";
          # Not a secret: a local model asks for no key, but LiteLLM's client refuses to call one without.
          OPENAI_API_KEY = "unused";
        };
        # Bearer authentication belongs to nginx; the upstream is reachable only from this host.
        host = "127.0.0.1";
        openFirewall = false;
        port = 4000;
        settings = {
          general_settings = {
            # An upstream is contacted only for a request that has already passed the edge.
            background_health_checks = false;
            # LiteLLM won't start without a key of its own unless told so; nginx has checked the caller's token already.
            dangerously_permit_weak_or_unset_master_key = true;
            disable_env_credential_login = true;
            # The Nix registry is authoritative, with no database-backed control plane.
            store_model_in_db = false;
            store_prompts_in_spend_logs = false;
          };
          litellm_settings = {
            disable_hf_tokenizer_download = true;
            request_timeout = 3600;
            # Operational errors remain available without retaining prompts or completions.
            turn_off_message_logging = true;
            # Any remaining library fetch is still barred from private and loopback addresses.
            user_url_validation = true;
          };
          model_list = modelList;
          router_settings = {
            # A failed inference request must never be repeated behind its caller's back.
            num_retries = 0;
            stream_timeout = 3600;
            timeout = 3600;
          };
        };
      };
      nginx.virtualHosts."${gatewayAlias}.${fleet.domain}".locations."= /ai-gateway-auth" = {
        extraConfig = ''
          internal;
          proxy_pass_request_body off;
          proxy_set_header Authorization $http_authorization;
          proxy_set_header Content-Length "";
          proxy_set_header X-Original-URI "";
        '';
        proxyPass = "http://unix:/run/ai-gateway/auth.sock";
        recommendedProxySettings = false;
      };
    };

    systemd.services = {
      ai-gateway-auth = {
        description = "Authenticate bearer tokens for the AI gateway";
        before = [ "nginx.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          AmbientCapabilities = "";
          CapabilityBoundingSet = "";
          ExecStart = "${authenticator}/bin/ai-gateway-auth";
          Group = config.services.nginx.group;
          LoadCredential = lib.mapAttrsToList (
            owner: _: "${owner}:${config.age.secrets."llm-${owner}".path}"
          ) tokenSecretFiles;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          Restart = "on-failure";
          RestrictAddressFamilies = [ "AF_UNIX" ];
          RuntimeDirectory = "ai-gateway";
          RuntimeDirectoryMode = "0750";
          UMask = "0117";
          User = "ai-gateway-auth";
        };
      };
      nginx = {
        after = [ "ai-gateway-auth.service" ];
        wants = [ "ai-gateway-auth.service" ];
      };
    };

    users = {
      groups.ai-gateway-auth = { };
      users.ai-gateway-auth = {
        group = "ai-gateway-auth";
        isSystemUser = true;
      };
    };
  };
}
