{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.messageDigest;
  hostName = config.networking.hostName;
  passNames = [
    "gather"
    "digest"
    "calendar"
  ];
  schedules = {
    gather = [
      "*-*-* 06:56:00"
      "*-*-* 07:26:00"
      "*-*-* 19:26:00"
    ];
    digest = [ "*-*-* 07:00:00" ];
    calendar = [
      "*-*-* 07:30:00"
      "*-*-* 19:30:00"
    ];
  };
  stateDir = name: "/var/lib/hermes-message-digest-${name}";
  userName = name: "hermes-${name}";

  inboxPython = pkgs.python3.withPackages (ps: [
    ps.aiohttp
    ps.caldav
    ps.mcp
    (ps.matrix-nio.override { withVodozemac = true; })
    ps.pycryptodome
    ps.telethon
    ps.unpaddedbase64
  ]);

  modelProbe = pkgs.writers.writePython3Bin "hermes-model-probe" { } ''
    import json
    import os
    import sys
    import time
    import urllib.request


    def main():
        base_url = os.environ["OPENAI_BASE_URL"].rstrip("/")
        token = os.environ["OPENAI_API_KEY"]
        payload = {
            "model": os.environ["OPENAI_MODEL"],
            "messages": [
                {
                    "role": "user",
                    "content": "Count from one to thirty, one number per line.",
                }
            ],
            "max_tokens": 90,
        }
        request = urllib.request.Request(
            base_url + "/chat/completions",
            data=json.dumps(payload).encode("utf-8"),
            headers={
                "Authorization": "Bearer " + token,
                "Content-Type": "application/json",
            },
            method="POST",
        )
        started = time.monotonic()
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                answer = json.load(response)
            elapsed = max(time.monotonic() - started, 0.001)
            tokens = int(answer["usage"]["completion_tokens"])
            if tokens <= 0:
                raise ValueError("the answer has no completion tokens")
            floor = float(os.environ["MODEL_MIN_TPS"])
        except Exception as error:
            print(f"model probe failed: {error}", file=sys.stderr)
            return 1

        rate = tokens / elapsed
        print(f"{rate:.3f}")
        return 0 if rate >= floor else 1


    if __name__ == "__main__":
        sys.exit(main())
  '';

  personNames = lib.attrNames cfg.people;
  personPattern =
    if personNames == [ ] then "__no_watch_configured__" else lib.concatStringsSep "|" personNames;

  # A person who hasn't handed theirs in yet has empty files here.
  secretPaths = name: [

    config.age.secrets."hermes-${name}".path
    config.age.secrets."hermes-room-${name}".path
    config.age.secrets."hermes-model-${name}".path
  ];

  credentialsFor =
    name: watch:
    [
      "sign-ins:${config.age.secrets."hermes-${name}".path}"
      "room:${config.age.secrets."hermes-room-${name}".path}"
      "model-token:${config.age.secrets."hermes-model-${name}".path}"
      "matrix-identity:${config.age.secrets.hermes-matrix-identity.path}"
    ]
    ++
      lib.optional (watch.vikunja != null)
        "vikunja-token:${config.age.secrets."hermes-vikunja-${name}".path}";

  hermesConfig =
    name: watch:
    (pkgs.formats.yaml { }).generate "hermes-message-digest-${name}.yaml" {
      agent.reasoning_effort = "medium";
      approvals.mode = "off";
      mcp_servers.inbox = {
        command = "${inboxPython}/bin/python";
        args = [ "${./inbox.py}" ];
        env = {
          INBOX_CREDENTIALS = "\${INBOX_CREDENTIALS}";
          INBOX_MATRIX_IDENTITY = "\${INBOX_MATRIX_IDENTITY}";
          INBOX_ROOM_CREDENTIALS = "\${INBOX_ROOM_CREDENTIALS}";
          INBOX_STATE_DIR = "\${INBOX_STATE_DIR}";
        }
        // lib.optionalAttrs (watch.vikunja != null) {
          INBOX_VIKUNJA_TOKEN_FILE = "\${INBOX_VIKUNJA_TOKEN_FILE}";
          INBOX_VIKUNJA_URL = "\${INBOX_VIKUNJA_URL}";
        };
        tools.include = [
          "apply_answers"
          "apply_order"
          "events"
          "new_messages"
          "orders"
          "pending_proposals"
          "plan_projects"
          "post_digest"
          "post_message"
          "propose_event"
          "propose_plan"
          "save_items"
          "saved_items"
        ];
      };
      model = {
        default = "main-model-guest";
        provider = "fleet";
      };
      providers.fleet = {
        api = fleet.inference.main.baseUrl;
        api_key = "\${OPENAI_API_KEY}";
        discover_models = false;
      };
      security.allow_lazy_installs = false;
      # Its few tools are offered outright, not behind a search for tools.
      tools.tool_search.enabled = "off";
      updates.check = false;
    };

  passRunner =
    name: watch: pass:
    let
      directory = stateDir name;
    in
    pkgs.writeShellScript "hermes-${pass}-${name}" ''
      set -euo pipefail
      umask 077

      ${lib.optionalString (pass != "gather") ''
        if [ -e ${lib.escapeShellArg "${directory}/paused"} ]; then
          exit 0
        fi
      ''}

      export OPENAI_API_KEY
      OPENAI_API_KEY="$(${pkgs.coreutils}/bin/cat "$CREDENTIALS_DIRECTORY/model-token")"
      if [ -z "$OPENAI_API_KEY" ]; then
        printf '%s\n' 'The model token is empty.' >&2
        exit 1
      fi
      export INBOX_CREDENTIALS="$CREDENTIALS_DIRECTORY/sign-ins"
      export INBOX_MATRIX_IDENTITY="$CREDENTIALS_DIRECTORY/matrix-identity"
      export INBOX_ROOM_CREDENTIALS="$CREDENTIALS_DIRECTORY/room"
      export INBOX_VIKUNJA_TOKEN_FILE="$CREDENTIALS_DIRECTORY/vikunja-token"
      plans=unavailable
      if [ -s "$INBOX_VIKUNJA_TOKEN_FILE" ]; then
        plans=available
      fi

      ${pkgs.coreutils}/bin/mkdir -p "$HERMES_HOME" "$INBOX_STATE_DIR" "$HOME/workspace"
      exec 9>"$HOME/pass.lock"
      ${pkgs.util-linux}/bin/flock 9
      ${pkgs.coreutils}/bin/install -m 600 ${hermesConfig name watch} "$HERMES_HOME/config.yaml"
      cd "$HOME/workspace"

      # A deferred pass has touched neither messages nor proposals, so the next slot retries the whole pass.
      if ! rate="$(${modelProbe}/bin/hermes-model-probe)"; then
        printf 'The main model is unavailable or below %s tokens/s (%s); deferring %s.\n' \
          "$MODEL_MIN_TPS" "''${rate:-unavailable}" ${lib.escapeShellArg pass} >&2
        exit 0
      fi

      {
        ${pkgs.coreutils}/bin/printf 'Pass: %s\nLanguage: %s\nVikunja plans: %s\n\n' \
          ${lib.escapeShellArg pass} \
          ${lib.escapeShellArg watch.language} \
          "$plans"
        ${pkgs.coreutils}/bin/cat ${./passes.md}
      } | ${pkgs.hermes-agent}/bin/hermes chat --query-file - --oneshot --toolsets memory,inbox
    '';

  serviceFor = name: watch: pass: {
    after = [ "network-online.target" ];
    description = "Hermes ${pass} pass for ${name}";
    environment = {
      HOME = stateDir name;
      HERMES_CONFIG_BACKEND = "file";
      HERMES_HOME = "${stateDir name}/.hermes";
      INBOX_STATE_DIR = "${stateDir name}/inbox";
      MODEL_MIN_TPS = toString cfg.minimumModelTokensPerSecond;
      OPENAI_BASE_URL = fleet.inference.main.baseUrl;
      OPENAI_MODEL = "main-model-guest";
    }
    // lib.optionalAttrs (watch.vikunja != null) {
      INBOX_VIKUNJA_URL = watch.vikunja.url;
    };
    serviceConfig = {
      AmbientCapabilities = "";
      CapabilityBoundingSet = "";
      ExecStart = passRunner name watch pass;
      Group = userName name;
      LoadCredential = credentialsFor name watch;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
      StateDirectory = "hermes-message-digest-${name}";
      StateDirectoryMode = "0700";
      Type = "oneshot";
      UMask = "0077";
      User = userName name;
    };
    unitConfig.ConditionFileNotEmpty = secretPaths name;
    wants = [ "network-online.target" ];
  };

  watchServices = lib.listToAttrs (
    lib.concatLists (
      lib.mapAttrsToList (
        name: watch:
        map (pass: {
          name = "hermes-${pass}-${name}";
          value = serviceFor name watch pass;
        }) passNames
      ) cfg.people
    )
  );

  watchTimers = lib.listToAttrs (
    lib.concatLists (
      lib.mapAttrsToList (
        name: watch:
        map (pass: {
          name = "hermes-${pass}-${name}";
          value = {
            timerConfig = {
              OnCalendar = schedules.${pass};
              Persistent = true;
            };
            unitConfig.ConditionFileNotEmpty = secretPaths name;
            wantedBy = [ "timers.target" ];
          };
        }) passNames
      ) cfg.people
    )
  );

  chatsNow = pkgs.writeShellApplication {
    name = "chats-now";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
        printf 'Usage: chats-now <person> [gather|digest|calendar]\n' >&2
        exit 2
      fi
      person=$1
      pass=''${2:-gather}
      case "$person" in
        ${personPattern}) ;;
        *)
          printf 'Unknown watch person: %s\n' "$person" >&2
          exit 2
          ;;
      esac
      case "$pass" in
        gather|digest|calendar) ;;
        *)
          printf 'Unknown pass: %s\n' "$pass" >&2
          exit 2
          ;;
      esac
      exec systemctl start --wait "hermes-$pass-$person.service"
    '';
  };

  chatsWatch = pkgs.writeShellApplication {
    name = "chats-watch";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if [ "$#" -ne 2 ]; then
        printf 'Usage: chats-watch <person> stop|start|status\n' >&2
        exit 2
      fi
      if [ "$(id -u)" -ne 0 ]; then
        printf 'Run it with sudo: only the watch itself and root can see its state.\n' >&2
        exit 1
      fi
      person=$1
      action=$2
      case "$person" in
        ${personPattern}) ;;
        *)
          printf 'Unknown watch person: %s\n' "$person" >&2
          exit 2
          ;;
      esac
      directory="/var/lib/hermes-message-digest-$person"
      case "$action" in
        start)
          rm -f "$directory/paused"
          ;;
        status)
          if [ "$(id -u)" -ne 0 ]; then
            printf 'Only root can read whether a watch is paused: run this with sudo.\n' >&2
            exit 1
          fi
          if [ -f "$directory/paused" ]; then
            printf 'paused by %s\n' "$(cat "$directory/paused")"
          else
            printf 'running\n'
          fi
          ;;
        stop)
          # Gathering continues while paused so the person's own room can still supply a resume order.
          umask 077
          install -d -m 0700 -o "hermes-$person" -g "hermes-$person" "$directory"
          printf '%s\n' "''${SUDO_USER:-root}" > "$directory/paused"
          chown "hermes-$person:hermes-$person" "$directory/paused"
          chmod 0600 "$directory/paused"
          ;;
        *)
          printf 'Unknown action: %s\n' "$action" >&2
          exit 2
          ;;
      esac
    '';
  };
in
{
  options.homelab.messageDigest = {
    minimumModelTokensPerSecond = lib.mkOption {
      default = 10;
      description = "The measured short-answer rate below which every scheduled or manually requested pass defers without advancing its state.";
      type = lib.types.ints.positive;
    };
    matrixIdentitySecret = lib.mkOption {
      default = secrets + "/${hostName}/hermes-matrix-identity.age";
      description = "The agenix file with the shared watch account's MASTER_KEY and SELF_SIGNING_KEY assignments, two Ed25519 seeds in base64. Each watch signs its own device with them, since Matrix clients send room keys only to devices their own account has signed.";
      type = lib.types.path;
    };
    people = lib.mkOption {
      default = { };
      description = "Isolated chat watches by person. Each watch has its own system user, Hermes home, inbox process, credentials and state.";
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, ... }:
          {
            options = {
              language = lib.mkOption {
                default = "Russian";
                description = "The language used for distilled items, digests and proposals.";
                type = lib.types.str;
              };
              modelTokenSecret = lib.mkOption {
                default = secrets + "/shared/llm-${name}.age";
                description = "The agenix file containing this watch's bare main-model bearer token. Set this explicitly when the person has no personal shared token.";
                type = lib.types.path;
              };
              roomSecret = lib.mkOption {
                default = secrets + "/${hostName}/hermes-room-${name}.age";
                description = "The agenix file containing the posting bot's MATRIX_TOKEN and MATRIX_ROOM assignments.";
                type = lib.types.path;
              };
              signInSecret = lib.mkOption {
                default = secrets + "/${hostName}/hermes-${name}.age";
                description = "The agenix file containing this person's complete TOML sign-in bundle.";
                type = lib.types.path;
              };
              vikunja = lib.mkOption {
                default = null;
                description = "The planner connection for a person with a Vikunja account. Its token belongs to Hermes' own restricted bot user; null disables plan proposals.";
                type = lib.types.nullOr (
                  lib.types.submodule {
                    options = {
                      tokenSecret = lib.mkOption {
                        description = "The agenix file containing only the Hermes Vikunja bot's bare token.";
                        type = lib.types.path;
                      };
                      url = lib.mkOption {
                        description = "The Vikunja base URL, with or without its /api/v2 suffix.";
                        type = lib.types.str;
                      };
                    };
                  }
                );
              };
            };
          }
        )
      );
    };
  };

  config = {
    # systemd reads them as root and hands them to the units, so no watch can open the files themselves.
    age.secrets = lib.mkMerge (
      [
        (lib.mkIf (cfg.people != { }) {
          hermes-matrix-identity.file = cfg.matrixIdentitySecret;
        })
      ]
      ++ lib.mapAttrsToList (
        name: watch:
        {
          "hermes-${name}".file = watch.signInSecret;
          "hermes-model-${name}".file = watch.modelTokenSecret;
          "hermes-room-${name}".file = watch.roomSecret;
        }
        // lib.optionalAttrs (watch.vikunja != null) {
          "hermes-vikunja-${name}".file = watch.vikunja.tokenSecret;
        }
      ) cfg.people
    );

    assertions = lib.mapAttrsToList (name: _: {
      assertion = builtins.match "[a-z0-9]+(-[a-z0-9]+)*" name != null;
      message = "Message-watch people must have kebab-case names: ${name}.";
    }) cfg.people;

    environment.systemPackages = [
      chatsNow
      chatsWatch
    ];

    systemd = {
      services = watchServices;
      timers = watchTimers;
    };

    users = {
      groups = lib.mapAttrs' (name: _: lib.nameValuePair (userName name) { }) cfg.people;
      users = lib.mapAttrs' (
        name: _:
        lib.nameValuePair (userName name) {
          createHome = false;
          group = userName name;
          home = stateDir name;
          isSystemUser = true;
        }
      ) cfg.people;
    };
  };
}
