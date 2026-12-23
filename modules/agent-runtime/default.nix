{
  fleet,
  lib,
  modules,
  pkgs,
  ...
}:

let
  anthropicSkillNames = [
    "docx"
    "pdf"
    "pptx"
    "web-artifacts-builder"
    "xlsx"
  ];

  mainModel = fleet.inference.main;

  # What the skills call in any folder. A project's own tools come first on its PATH.
  skillPrograms = [
    (pkgs.python3.withPackages (python: [
      python.defusedxml
      python.lxml
      python.numpy
      python.openpyxl
      python.pandas
      python.pdf2image
      python.pdfplumber
      python.pillow
      python.pypdf
      python.pypdfium2
      python.python-docx
      python.python-pptx
      python.pyyaml
      python.reportlab
    ]))
    pkgs.libreoffice
    pkgs.nodejs
    pkgs.pandoc
    pkgs.pnpm
    pkgs.poppler-utils
    pkgs.qpdf
    pkgs.uv
  ];

  runtimeRules = pkgs.writeText "agent-runtime-rules.md" ''
    # Agent runtime

    At the start of a session, run `agent-runtime-check --if-changed`. It returns at once unless the agents, their
    managed settings or the jails changed since it last passed; then it checks them and claude-mem. Report a failure
    rather than claiming that those restrictions or memory work.

    Do not enable the agents' built-in subagents, private memories, sandbox bypasses or approval prompts.
  '';

  containerModule =
    { config, devbox, ... }:
    let
      person = devbox.user;
      inherit (devbox) home workspace;
      personalFile = "${home}/.agents/me.md";

      agentPackages = pkgs.homelab.agents;
      claudeProgram = lib.getExe (builtins.elemAt agentPackages 0);
      proxyPorts = {
        http = 3128;
        socks = 1080;
      };
      codexProgram = lib.getExe (builtins.elemAt agentPackages 1);
      opencodeProgram = lib.getExe (builtins.elemAt agentPackages 2);

      statePaths = [
        "${home}/.cache"
        "${home}/.cargo"
        "${home}/.claude"
        "${home}/.claude-mem"
        "${home}/.codex"
        "${home}/.config/opencode"
        "${home}/.local/share/direnv"
        "${home}/.local/share/opencode"
        "${home}/.local/share/pnpm"
        "${home}/.local/share/uv"
        "${home}/.local/state/nix"
        "${home}/.local/state/opencode"
        "${home}/.local/state/site"
        "${home}/.npm"
      ];

      runtimeData = pkgs.writeText "agent-runtime-${person}.json" (
        builtins.toJSON {
          bubblewrap = lib.getExe pkgs.bubblewrap;
          commands = {
            claude = claudeProgram;
            codex = codexProgram;
            opencode = opencodeProgram;
            python = "${pkgs.python3}/bin/python3";
          };
          inherit
            home
            personalFile
            statePaths
            workspace
            ;
          worktrees = "${home}/.t3/worktrees";
          jail = ./session-jail.py;
          memoryExpected = builtins.removeAttrs config.homelab.memory.noteTakerEnvironment [
            "DO_NOT_TRACK"
          ];
          memoryWorkerUrl = config.homelab.memory.noteTakerEnvironment.CLAUDE_MEM_WORKER_URL;
        }
      );

      sessionWrapper =
        agent: program:
        pkgs.writeShellScript "agent-session-${agent}-${person}" ''
          exec ${pkgs.python3}/bin/python3 ${./session-jail.py} \
            --config ${runtimeData} --agent ${agent} -- ${program} "$@"
        '';

      claudeWrapper = sessionWrapper "claude" claudeProgram;
      codexWrapper = sessionWrapper "codex" codexProgram;
      opencodeWrapper = sessionWrapper "opencode" opencodeProgram;

      checkCommand = pkgs.writeShellApplication {
        name = "agent-runtime-check";
        runtimeInputs = agentPackages ++ [
          pkgs.bubblewrap
          pkgs.coreutils
          pkgs.python3
        ];
        text = ''
          exec ${pkgs.python3}/bin/python3 ${./first-run.py} --config ${runtimeData} check "$@"
        '';
      };
    in
    {
      environment = {
        etc = {
          "claude-code/managed-settings.json".text = lib.mkForce (
            builtins.toJSON {
              autoMemoryEnabled = false;
              enableAllProjectMcpServers = true;
              env = {
                CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1";
                CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1";
                CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL = "1";
                DISABLE_UPDATES = "1";
              };
              permissions = {
                # An allow rule must name its server; nothing here waits for a person who may be away.
                allow = [
                  "WebFetch"
                  "WebSearch"
                ]
                ++ map (name: "mcp__${name}__*") (
                  lib.attrNames config.homelab.mcp ++ [ "plugin_claude-mem_mcp-search" ]
                );
                defaultMode = "acceptEdits";
                deny = [
                  "Agent"
                  "Task"
                ];
                disableAutoMode = "disable";
                disableBypassPermissionsMode = "disable";
              };
              sandbox = {
                allowUnsandboxedCommands = false;
                autoAllowBashIfSandboxed = true;
                # A box is a container, where the sandbox can't mount a /proc of its own; its write walls are the same.
                enableWeakerNestedSandbox = true;
                enabled = true;
                failIfUnavailable = true;
                filesystem = {
                  allowWrite = statePaths;
                  denyWrite = [ personalFile ];
                };
                # The walls are for writing. With proxies of ours the sandbox neither filters connections nor asks.
                network = {
                  allowAllUnixSockets = true;
                  httpProxyPort = proxyPorts.http;
                  socksProxyPort = proxyPorts.socks;
                };
              };
            }
          );

          "codex/config.toml".text = lib.mkForce ''
            approval_policy = "never"
            check_for_update_on_startup = false
            sandbox_mode = "workspace-write"

            [analytics]
            enabled = false

            [feedback]
            enabled = false

            [otel]
            metrics_exporter = "none"

            [sandbox_workspace_write]
            network_access = true
            writable_roots = [ ${lib.concatMapStringsSep ", " builtins.toJSON statePaths} ]
          '';

          "codex/requirements.toml".text = lib.mkForce ''
            allowed_approval_policies = [ "never" ]
            allowed_sandbox_modes = [ "read-only", "workspace-write" ]
            approval_policy = "never"
            sandbox_mode = "workspace-write"

            [features]
            memories = false
            multi_agent = false
            multi_agent_v2 = false
          '';

          "opencode/opencode.json".text = lib.mkForce (
            builtins.toJSON {
              experimental.home_memory = false;
              model = "llm/${mainModel.model}";
              permissions = [
                {
                  action = "external_directory";
                  effect = "deny";
                  resource = "*";
                }
                {
                  action = "subagent";
                  effect = "deny";
                  resource = "*";
                }
              ];
              policies = [
                {
                  action = "tool.use";
                  effect = "deny";
                  resource = "external_directory:*";
                }
                {
                  action = "tool.use";
                  effect = "deny";
                  resource = "subagent:*";
                }
              ];
              providers.llm = {
                models.${mainModel.model} = {
                  capabilities = {
                    # opencode takes a model it doesn't know for text-only.
                    input = [
                      "text"
                      "image"
                    ];
                    output = [ "text" ];
                    # A session starts without a level, which the server reads as medium.
                    reasoning = {
                      effort = [
                        "low"
                        "medium"
                        "xhigh"
                      ];
                      supported = true;
                    };
                    tools = true;
                  };
                  limit = {
                    context = mainModel.contextTokens;
                    # Thinking counts as output, and opencode shortens a conversation once only this much is left.
                    output = 65536;
                  };
                };
                name = "The fleet's own model";
                package = "@opencode/ai/providers/openai-compatible";
                settings = {
                  apiKey = "{file:${config.homelab.mcpTokenFile}}";
                  baseURL = mainModel.baseUrl;
                };
              };
              update = "disable";
            }
          );

          "t3code/policy.json".text = lib.mkForce (
            builtins.toJSON {
              limits = {
                connect = false;
                providers = {
                  allowedDrivers = [
                    "claudeAgent"
                    "codex"
                    "opencode"
                  ];
                  instances = {
                    claudeAgent = {
                      binaryPath = claudeWrapper;
                      locked = true;
                    };
                    codex = {
                      binaryPath = codexWrapper;
                      locked = true;
                    };
                    opencode = {
                      binaryPath = opencodeWrapper;
                      locked = true;
                    };
                  };
                };
                telemetry = false;
                updates.mode = "off";
              };
              organization = "devbox";
              schemaVersion = 1;
            }
          );
        };

        # Claude Code otherwise keeps its login and settings in a file of the home folder itself, which the jail closes.
        sessionVariables.CLAUDE_CONFIG_DIR = "${home}/.claude";
        systemPackages = [
          checkCommand
          pkgs.bubblewrap
        ]
        ++ skillPrograms;
      };

      services = {
        microsocks = {
          enable = true;
          ip = "127.0.0.1";
          port = proxyPorts.socks;
        };
        tinyproxy = {
          enable = true;
          settings = {
            Listen = "127.0.0.1";
            Port = proxyPorts.http;
          };
        };
      };

      systemd.services = {
        agent-runtime-install = {
          description = "Install this box's agent runtime";
          environment = {
            CODEX_HOME = "${home}/.codex";
            HOME = home;
            OPENCODE_DISABLE_AUTOUPDATE = "true";
            OPENCODE_DISABLE_MODELS_FETCH = "true";
          };
          path = agentPackages ++ [
            pkgs.git
            pkgs.python3
          ];
          serviceConfig = {
            ExecStart = "${pkgs.python3}/bin/python3 ${./first-run.py} --config ${runtimeData} install";
            Group = "users";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ReadWritePaths = [ home ];
            RemainAfterExit = true;
            Type = "oneshot";
            UMask = "0077";
            User = person;
            WorkingDirectory = home;
          };
        };

        devbox-sessions = {
          after = [ "agent-runtime-install.service" ];
          environment = {
            OPENCODE_DISABLE_AUTOUPDATE = "true";
            OPENCODE_DISABLE_MODELS_FETCH = "true";
          };
          requires = [ "agent-runtime-install.service" ];
        };
      };
    };
in
{
  imports = [
    modules.claude-mem
    modules.devbox
  ];

  config.homelab.devbox = {
    containerModules = [ containerModule ];
    rules = [ runtimeRules ];
    skills = lib.genAttrs anthropicSkillNames (name: pkgs.homelab.anthropic-skills + "/${name}");
  };
}
