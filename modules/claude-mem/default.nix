{
  config,
  lib,
  modules,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.devbox;
  memoryPackage = pkgs.homelab.claude-mem;
  workerProgram = "${memoryPackage}/lib/claude-mem/plugin/scripts/worker-service.cjs";

  containerModule =
    { config, devbox, ... }:
    let
      person = devbox.user;
      dataDir = "${devbox.home}/.claude-mem";
      tokenPath = "/run/agent-memory/gateway-token";

      # Observation and summary switches are read from each agent's environment when its hooks run.
      # Leaving the summary switch unset preserves the Stop-hook summary while tool observations stay off.
      managedEnvironment = {
        CLAUDE_MEM_DISABLE_OBSERVATION = "1";
        # With the worker's address set, "auto" takes it for another machine's, and without an upload token a reply's
        # summary is then dropped in silence, loopback or not.
        CLAUDE_MEM_HOOK_SPOOL_TRANSPORT = "filesystem";
        # A session's start otherwise shows an advertisement and two pointers; the agent's own line stays.
        CLAUDE_MEM_CONTEXT_SHOW_TERMINAL_OUTPUT = "false";
        # Usage reporting is otherwise on by default; the standard switch covers other programs too.
        CLAUDE_MEM_TELEMETRY = "0";
        DO_NOT_TRACK = "1";
      };
      commonEnvironment =
        (builtins.removeAttrs config.homelab.memory.searchEnvironment [
          "CLAUDE_MEM_DISABLE_SUMMARY"
        ])
        // managedEnvironment;
      # The worker, not the session, decides what a session starts with, so it needs both sets.
      workerEnvironment =
        commonEnvironment
        // (builtins.removeAttrs config.homelab.memory.noteTakerEnvironment [
          "CLAUDE_MEM_DISABLE_SUMMARY"
        ]);
      workerTools = [
        pkgs.bun
        pkgs.git
        pkgs.nodejs
        pkgs.procps
        pkgs.uv
        pkgs.which
      ];
      workerUrl =
        let
          configuredUrl = commonEnvironment.CLAUDE_MEM_WORKER_URL or "";
        in
        if configuredUrl != "" then
          configuredUrl
        else
          "http://${commonEnvironment.CLAUDE_MEM_WORKER_HOST}:${commonEnvironment.CLAUDE_MEM_WORKER_PORT}";

      # The settings endpoint does not expose what only the process reads.
      expectedEnvironment = lib.filterAttrs (name: _: !(lib.hasPrefix "CLAUDE_MEM_DISABLE_" name)) (
        builtins.removeAttrs workerEnvironment [
          "CLAUDE_MEM_TELEMETRY"
          "CLAUDE_MEM_WORKER_AUTOSTART"
          "DO_NOT_TRACK"
        ]
      );
      expectedSettings = pkgs.writeText "agent-memory-${person}-expected.json" (
        builtins.toJSON expectedEnvironment
      );
      install = pkgs.writeShellScript "agent-memory-install-${person}" ''
        set -eu
        # The worker starts only after this, so a lock found here is from a box that was stopped halfway, and the installer
        # would wait a minute and a half for it.
        rm -f "$HOME/.claude-mem/spawn.lock"
        # The installer copies its own files with their modes and then edits the copies, which the store's read-only
        # ones refuse, so it gets a writable copy of itself.
        chmod -R u+w "$HOME/.claude/plugins" 2>/dev/null || true
        cp -r --no-preserve=mode,ownership ${memoryPackage}/lib/claude-mem "$TMPDIR/claude-mem"
        chmod +x "$TMPDIR/claude-mem/plugin/node_modules/tree-sitter-cli/tree-sitter"
        for ide in claude-code codex-cli opencode; do
          # The installer has no generic-endpoint choice; the managed worker environment selects the real provider.
          node "$TMPDIR/claude-mem/dist/npx-cli/index.js" install \
            --ide "$ide" \
            --provider claude \
            --no-auto-start
        done
        rm -rf "$TMPDIR/claude-mem"
      '';
      check = pkgs.writeShellApplication {
        name = "agent-memory-check";
        runtimeInputs = [
          memoryPackage
          pkgs.coreutils
          pkgs.curl
          pkgs.python3
        ];
        text = ''
          ${lib.concatStringsSep "\n" (
            lib.mapAttrsToList (name: value: "export ${name}=${lib.escapeShellArg value}") workerEnvironment
          )}
          export HOME=${lib.escapeShellArg devbox.home}
          CLAUDE_MEM_OPENAI_COMPAT_API_KEY="$(cat ${tokenPath})"
          export CLAUDE_MEM_OPENAI_COMPAT_API_KEY

          for _attempt in {1..60}; do
            if curl --fail --silent --show-error ${workerUrl}/api/readiness >/dev/null; then
              break
            fi
            sleep 1
          done
          curl --fail --silent --show-error ${workerUrl}/api/readiness >/dev/null

          python3 - ${expectedSettings} ${workerUrl}/api/settings <<'PY'
          import json
          import sys
          import urllib.request


          def normalized(value):
              if isinstance(value, bool):
                  return "true" if value else "false"
              if isinstance(value, (dict, list)):
                  return json.dumps(value, separators=(",", ":"), sort_keys=True)
              return str(value)


          with open(sys.argv[1], encoding="utf-8") as stream:
              expected = json.load(stream)
          with urllib.request.urlopen(sys.argv[2], timeout=10) as response:
              actual = json.load(response)

          failures = []
          for key, expected_value in expected.items():
              if key not in actual:
                  failures.append(f"{key} is absent")
              elif normalized(actual[key]) != normalized(expected_value):
                  failures.append(f"{key} does not have its managed value")
          if failures:
              raise SystemExit("agent-memory settings check failed: " + "; ".join(failures))
          PY

          # The doctor judges the first claude-mem on the path as the hooks' launcher, and the packaged command isn't it.
          PATH="$HOME/.local/bin:$PATH" ${lib.getExe memoryPackage} doctor
          claude-mem search "session memory acceptance"

          python3 - ${tokenPath} <<'PY'
          import json
          import os
          import sys
          import urllib.request

          with open(sys.argv[1], encoding="utf-8") as stream:
              token = stream.read().rstrip("\r\n")
          if not token or "\n" in token or "\r" in token:
              raise SystemExit("the gateway token must be one non-empty line")

          payload = {
              "max_tokens": 1,
              "messages": [{"role": "user", "content": "Reply with ready."}],
              "model": os.environ["CLAUDE_MEM_OPENAI_COMPAT_MODEL"],
              "reasoning": {"enabled": False},
              "temperature": 0,
          }
          request = urllib.request.Request(
              os.environ["CLAUDE_MEM_OPENAI_COMPAT_BASE_URL"].rstrip("/")
              + "/chat/completions",
              data=json.dumps(payload).encode(),
              headers={
                  "Authorization": f"Bearer {token}",
                  "Content-Type": "application/json",
              },
              method="POST",
          )
          with urllib.request.urlopen(request, timeout=120) as response:
              answer = json.load(response)
          if not answer.get("choices"):
              raise SystemExit("the note-taker endpoint returned no answer")
          PY

          printf '%s\n' 'agent-memory: settings, note-taker and search checks passed'
        '';
      };
    in
    {
      imports = [ modules.mcp-search-past-sessions ];

      environment = {
        sessionVariables = commonEnvironment;
        systemPackages = [
          check
          memoryPackage
        ];
      };

      homelab.memory.dataDir = dataDir;

      systemd = {
        services = {
          agent-memory-install = {
            description = "Install session-memory hooks for this box's agents";
            environment = commonEnvironment // {
              HOME = devbox.home;
              TMPDIR = "/tmp";
            };
            # The installer registers its hooks through the agents' own commands.
            path = workerTools ++ [ "/run/current-system/sw" ];
            serviceConfig = {
              ExecStart = install;
              Group = "users";
              NoNewPrivileges = true;
              PrivateTmp = true;
              Type = "oneshot";
              UMask = "0077";
              User = person;
              WorkingDirectory = devbox.home;
            };
          };
          agent-memory-worker = {
            after = [ "agent-memory-install.service" ];
            description = "Session-memory worker shared by every agent on this box";
            environment = workerEnvironment // {
              HOME = devbox.home;
              UV_PYTHON_INSTALL_DIR = "${dataDir}/python";
              # The index's compiled parts find their libraries only through uv's own Python.
              UV_PYTHON_PREFERENCE = "only-managed";
            };
            path = workerTools;
            requires = [ "agent-memory-install.service" ];
            script = ''
              export CLAUDE_MEM_OPENAI_COMPAT_API_KEY="$(cat ${tokenPath})"
              exec bun ${workerProgram} --daemon
            '';
            serviceConfig = {
              CapabilityBoundingSet = "";
              Group = "users";
              NoNewPrivileges = true;
              PrivateDevices = true;
              PrivateTmp = true;
              ProtectSystem = "strict";
              # The search index downloads its program and its language model into the cache of whoever runs it.
              BindPaths = [ "${dataDir}/cache:${devbox.home}/.cache" ];
              ReadWritePaths = [ dataDir ];
              Restart = "always";
              RestartSec = 2;
              RestrictAddressFamilies = [
                "AF_UNIX"
                "AF_INET"
                "AF_INET6"
              ];
              UMask = "0077";
              User = person;
              WorkingDirectory = devbox.home;
            };
            wantedBy = [ "multi-user.target" ];
          };
          agentq = {
            after = [ "agent-memory-worker.service" ];
            environment = commonEnvironment;
            wants = [ "agent-memory-worker.service" ];
          };
          devbox-sessions = {
            after = [ "agent-memory-worker.service" ];
            environment = commonEnvironment;
            wants = [ "agent-memory-worker.service" ];
          };
        };
        tmpfiles.rules = [
          "d ${dataDir} 0700 ${person} users - -"
          "d ${dataDir}/cache 0700 ${person} users - -"
          "d ${devbox.home}/.cache 0755 ${person} users - -"
        ];
      };
    };

  acceptanceRules = pkgs.writeText "agent-memory-rules.md" ''
    # Session memory

    `agent-memory-check` checks the effective settings, the shared worker, the live helper-priority note-taker route
    and search; `agent-runtime-check` runs it too. Report a failure instead of claiming that memory works.

    The three agents share the box's session-memory database through its worker. Each agent's Stop hook records one
    reply-end summary; per-tool observations are disabled. Search memory only when you explicitly need earlier work.
    Do not add observations, summaries, file context or other memory content to instructions, prompts or session
    starts, and do not enable either agent's own memory or generated `CLAUDE.md` files.
  '';
in
{
  config = {
    age.secrets = lib.mapAttrs' (
      person: _:
      lib.nameValuePair "llm-${person}" {
        file = secrets + "/shared/llm-${person}.age";
        # The box worker runs as its owner, whose UID is shared with the same person's host account.
        mode = "0400";
        owner = person;
      }
    ) cfg.boxes;

    containers = lib.mapAttrs' (
      person: box:
      let
        tokenPath = "/run/agent-memory/gateway-token";
      in
      lib.nameValuePair box.containerName {
        bindMounts.${tokenPath} = {
          hostPath = config.age.secrets."llm-${person}".path;
          isReadOnly = true;
        };
      }
    ) cfg.boxes;

    homelab.devbox.containerModules = [ containerModule ];
    homelab.devbox.rules = [ acceptanceRules ];
  };
}
