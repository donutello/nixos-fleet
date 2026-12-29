{
  config,
  fleet,
  lib,
  modules,
  pkgs,
  ...
}:

let
  inherit (config.homelab.devbox) systemInstructions;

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
    managed settings or opencode's jail changed since it last passed; then it checks them and claude-mem. Report a
    failure rather than claiming that those settings or memory work.

    Do not enable the agents' built-in subagents, private memories or approval prompts. Where Claude Code has its
    subagents, their person turned them on: use them only in a project whose own instructions say so.
  '';

  containerModule =
    { config, devbox, ... }:
    let
      person = devbox.user;
      inherit (devbox) home workspace;
      personalFile = "${home}/.agents/me.md";

      agentPackages = pkgs.homelab.agents;
      claudeProgram = lib.getExe (builtins.elemAt agentPackages 0);
      codexProgram = lib.getExe (builtins.elemAt agentPackages 1);
      opencodeProgram = lib.getExe (builtins.elemAt agentPackages 2);

      # They work outside the box's queue and at the expense of their person's own plan, so each person decides.
      deniedClaudeTools = lib.optionals (!(fleet.people.${person}.claudeCodeSubagents or false)) [
        "Agent"
        "Task"
      ];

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
            deniedClaudeTools
            home
            personalFile
            statePaths
            workspace
            ;
          jail = ./session-jail.py;
          memoryExpected = builtins.removeAttrs config.homelab.memory.noteTakerEnvironment [
            "DO_NOT_TRACK"
          ];
          memoryWorkerUrl = config.homelab.memory.noteTakerEnvironment.CLAUDE_MEM_WORKER_URL;
        }
      );

      # t3code runs as a service, which has none of the login's variables.
      sessionWrapper =
        agent: program:
        pkgs.writeShellScript "agent-session-${agent}-${person}" ''
          export CLAUDE_CONFIG_DIR=${home}/.claude HOME=${home}
          exec ${program} "$@"
        '';

      claudeWrapper = sessionWrapper "claude" claudeProgram;
      codexWrapper = sessionWrapper "codex" codexProgram;
      opencodeWrapper = pkgs.writeShellScript "agent-session-opencode-${person}" ''
        exec ${pkgs.python3}/bin/python3 ${./session-jail.py} --config ${runtimeData} -- ${opencodeProgram} "$@"
      '';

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
      imports = [ ./remote-models.nix ];

      environment = {
        etc = {
          "claude-code/managed-settings.json".text = lib.mkForce (
            builtins.toJSON {
              autoMemoryEnabled = false;
              enableAllProjectMcpServers = true;
              env = {
                CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1";
                # Each thing by name: CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC also stops the account's limits being read.
                DISABLE_ERROR_REPORTING = "1";
                DISABLE_FEEDBACK_COMMAND = "1";
                DISABLE_TELEMETRY = "1";
                CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL = "1";
                DISABLE_UPDATES = "1";
              };
              # nixpkgs' wrapper forces plugin updates on again. One would replace the packaged claude-mem with a bare checkout.
              extraKnownMarketplaces.thedotmack = {
                autoUpdate = false;
                source = {
                  repo = "thedotmack/claude-mem";
                  source = "github";
                };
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
                defaultMode = "bypassPermissions";
                deny = deniedClaudeTools;
                disableAutoMode = "disable";
              };
              sandbox.enabled = false;
              # Otherwise a new box's first session waits for somebody to accept a warning about the mode.
              skipDangerousModePermissionPrompt = true;
            }
          );

          # Claude reads this in every session, wherever it starts; a workspace's AGENTS.md reaches only that workspace.
          "claude-code/CLAUDE.md" = lib.mkIf (systemInstructions != "") { text = systemInstructions; };

          "codex/config.toml".text = lib.mkForce ''
            approval_policy = "never"
            check_for_update_on_startup = false
            sandbox_mode = "danger-full-access"
            ${lib.optionalString (systemInstructions != "") ''
              developer_instructions = ${builtins.toJSON systemInstructions}
            ''}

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
            allowed_sandbox_modes = [ "read-only", "workspace-write", "danger-full-access" ]
            approval_policy = "never"
            sandbox_mode = "danger-full-access"

            [features]
            memories = false
            multi_agent = false
            multi_agent_v2 = false
          '';

          "opencode/opencode.json".text = lib.mkForce (
            builtins.toJSON {
              experimental.home_memory = false;
              mcp.servers = lib.mapAttrs (_: server: {
                command = [ server.stdio.command ];
                type = "local";
              }) (lib.filterAttrs (_: server: server.everywhere) config.homelab.mcp);
              model = "fleet/${mainModel.model}";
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
                # It asks which service to search with, which ends a run nobody is there to answer. search-web searches.
                {
                  action = "websearch";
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
              providers = {
                fleet = {
                  models.${mainModel.model} = {
                    capabilities = {
                      # opencode takes a model it doesn't know for text-only.
                      input = [
                        "text"
                        "image"
                      ];
                      output = [ "text" ];
                      # The server refuses any other level; see vllm-main-model's README. A session that names none is served too.
                      reasoning = {
                        effort = [
                          "low"
                          "high"
                          "max"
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
              }
              // lib.mapAttrs (_: remote: {
                models.${remote.model} = {
                  capabilities = {
                    input = [
                      "text"
                      "image"
                    ];
                    output = [ "text" ];
                    tools = true;
                  };
                  limit = {
                    context = remote.contextTokens;
                    output = remote.outputTokens;
                  };
                };
                name = remote.description;
                package = "@opencode/ai/providers/openai-compatible";
                settings = {
                  apiKey = "{file:${remote.keyFile}}";
                  baseURL = "http://127.0.0.1:${toString remote.port}/v1";
                };
              }) config.homelab.remoteModels;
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

        # Claude Code otherwise keeps its login in a file of the home folder itself, beside its other state.
        sessionVariables.CLAUDE_CONFIG_DIR = "${home}/.claude";
        systemPackages = [
          checkCommand
          pkgs.bubblewrap
        ]
        ++ skillPrograms;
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

  options.homelab.devbox.systemInstructions = lib.mkOption {
    default = "";
    description = ''
      What Claude and Codex in every box are told in every session, in a workspace or not. For the few things that must
      not depend on a workspace's assembled instructions.
    '';
    type = lib.types.lines;
  };

  config.homelab.devbox = {
    containerModules = [ containerModule ];
    rules = [ runtimeRules ];
    skills = lib.genAttrs anthropicSkillNames (name: pkgs.homelab.anthropic-skills + "/${name}");
  };
}
