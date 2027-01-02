{
  config,
  fleet,
  lib,
  modules,
  pkgs,
  ...
}:

let
  cfg = config.homelab.devbox;
  approvalHost = config.networking.hostName;
  approvalSocket = "/run/approval";
  localSkills =
    if builtins.pathExists ./skills then
      lib.mapAttrs' (name: _: lib.nameValuePair name (./skills + "/${name}")) (builtins.readDir ./skills)
    else
      { };
  projectPython = ./project.py;
  projectPromptHook = ''
    _devbox_project_refresh() {
      if [ "''${PWD-}" != "''${_devbox_project_pwd-}" ]; then
        _devbox_project_pwd=$PWD
        project refresh --auto
      fi
    }
  '';

  templates =
    (import ./templates.nix)
    // (
      let
        sites = import ./site-app-template.nix;
      in
      {
        site-app = sites.full;
        site-app-small = sites.small;
      }
    );
  # A template as a folder of plain files, since `nix flake init` and `project create` both copy it.
  templateTree =
    name: template:
    pkgs.runCommand "template-${name}" { } (
      "mkdir -p $out\n"
      + lib.concatMapStrings (path: "mkdir -p \"$out/${path}\"\n") (template.directories or [ ])
      + lib.concatStrings (
        lib.mapAttrsToList (path: text: ''
          install -Dm 0644 ${pkgs.writeText (baseNameOf path) text} "$out/${path}"
        '') template.files
      )
      + lib.concatStrings (
        lib.mapAttrsToList (path: target: ''
          mkdir -p "$(dirname "$out/${path}")"
          ln -s ${lib.escapeShellArg target} "$out/${path}"
        '') (template.links or { })
      )
    );
  # Those with a repository inside are whole workspaces, made by `project create`; the others only give a folder its tools.
  workspaceTemplates = lib.filterAttrs (_: template: template ? repository) templates;
  templatesFlake =
    let
      plain = lib.filterAttrs (_: template: !(template ? repository)) templates;
    in
    pkgs.writeTextDir "flake.nix" ''
      {
        outputs = _: {
          templates = {
      ${lib.concatStrings (
        lib.mapAttrsToList (name: template: ''
          "${name}" = {
            description = "A ${name} environment";
            path = ${templateTree name template};
          };
        '') plain
      )}
          };
        };
      }
    '';

  approvalRequest = pkgs.writeShellApplication {
    name = "approval-request";
    text = ''
      exec ${pkgs.python3}/bin/python3 ${../matrix-approval/approval.py} client --socket ${approvalSocket}/request.sock "$@"
    '';
  };

  # The audits it prints of a published skill come only with its telemetry on, and claude-mem's module switches
  # every program's off.
  skillsProgram = pkgs.writeShellApplication {
    name = "skills";
    text = ''
      unset DISABLE_TELEMETRY DO_NOT_TRACK
      exec ${lib.getExe pkgs.skills} "$@"
    '';
  };

  containerModule =
    { config, devbox, ... }:
    let
      generalRules = pkgs.concatText "devbox-general-rules.md" devbox.rules;
      projectData = pkgs.writeText "devbox-project.json" (
        builtins.toJSON {
          general = "/etc/devbox/general.md";
          git = lib.getExe pkgs.git;
          inherit (devbox) home;
          host = approvalHost;
          meVerb = "devbox-me-append-${devbox.user}";
          inherit (devbox) personalFile;
          person = devbox.user;
          templates = lib.mapAttrs (name: template: {
            repository = templateTree "${name}-repository" template.repository;
            workspace = templateTree name template;
          }) workspaceTemplates;
          servers = lib.mapAttrs (_: server: {
            inherit (server) enabledByDefault environment rules;
            inherit (server.stdio) args command;
          }) config.homelab.mcp;
          inherit (devbox) skills workspace;
        }
      );
      project = pkgs.writeShellApplication {
        name = "project";
        # An agent's shells load .envrc, which refreshes, before each command; its session refreshed when it started.
        # Answered here, since starting Python alone would cost each command a tenth of a second.
        text = ''
          [ "''${1-}" != refresh ] || [ -z "''${PROJECT_REFRESHED-}" ] || exit 0
          exec ${pkgs.python3}/bin/python3 ${projectPython} --config /etc/devbox/project.json "$@"
        '';
      };
      projectCheck = pkgs.writeShellApplication {
        name = "project-check";
        text = ''
          exec ${pkgs.python3}/bin/python3 ${projectPython} --config /etc/devbox/project.json check "$@"
        '';
      };
    in
    {
      imports = [ modules.mcp-servers ];

      environment = {
        etc = {
          "devbox/general.md".source = generalRules;
          "devbox/project.json".source = projectData;
        };
        systemPackages = [
          approvalRequest
          project
          projectCheck
          skillsProgram
        ];
      };

      # `nix flake init -t templates#<name>` gives a folder its tools.
      nix.registry.templates.to = {
        path = "${templatesFlake}";
        type = "path";
      };

      # direnv reloads on entry and watched changes, but not on a move between directories inside one workspace.
      programs = {
        bash.interactiveShellInit = ''
          ${projectPromptHook}
          PROMPT_COMMAND="_devbox_project_refresh''${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
        '';
        direnv.enable = true;
        zsh.interactiveShellInit = ''
          ${projectPromptHook}
          autoload -Uz add-zsh-hook
          add-zsh-hook chpwd _devbox_project_refresh
          _devbox_project_refresh
        '';
      };
    };
in
{
  imports = [ ../matrix-approval ];

  config = {
    containers = lib.mapAttrs' (
      _person: box:
      lib.nameValuePair box.containerName {
        bindMounts.${approvalSocket} = {
          hostPath = approvalSocket;
          isReadOnly = false;
        };
        bindMounts."/var/lib/devbox-me" = {
          hostPath = "${box.storageRoot}/me";
          isReadOnly = true;
        };
      }
    ) cfg.boxes;

    homelab = {
      approval = {
        channels = lib.mapAttrs (person: _: {
          approver = "@${person}:${fleet.domain}";
          secret = "agent-notice-${person}";
        }) fleet.people;
        commands = lib.concatMapAttrs (
          person: box:
          let
            command = verb: parameters: description: {
              "${approvalHost}/devbox-me-${verb}-${person}" = {
                arguments = map (name: {
                  inherit name;
                  pattern = ".+";
                }) parameters;
                argv = [
                  "${pkgs.python3}/bin/python3"
                  "${projectPython}"
                  "${verb}-me"
                  "${box.storageRoot}/me/me.md"
                  person
                  "--"
                ]
                ++ map (name: "{${name}}") parameters;
                channel = person;
                inherit description;
              };
            };
          in
          command "append" [
            "line"
          ] "Append one approved learning to ${person}'s personal agent instructions"
          // command "replace" [ "old" "new" ] "Replace one line of ${person}'s personal agent instructions"
          // command "remove" [ "line" ] "Remove one line from ${person}'s personal agent instructions"
        ) cfg.boxes;
        requesters = lib.mapAttrs (person: box: {
          box = box.containerName;
          channel = person;
        }) cfg.boxes;
      };
      devbox = {
        containerModules = [ containerModule ];
        skills = localSkills;
      };
    };

    systemd = {
      # The box can't write the folder, and the home it replaces is the box user's: the host copies the file over once.
      services =
        lib.mapAttrs' (
          person: box:
          lib.nameValuePair "devbox-me-${person}" {
            after = [ "systemd-tmpfiles-setup.service" ];
            before = [ "container@${box.containerName}.service" ];
            description = "Put ${person}'s personal agent instructions where their box only reads them";
            serviceConfig = {
              ExecStart = "${pkgs.python3}/bin/python3 ${projectPython} seed-me ${box.storageRoot}/me/me.md ${person} ${box.storageRoot}/home/.agents/me.md";
              RemainAfterExit = true;
              Type = "oneshot";
            };
            wantedBy = [ "multi-user.target" ];
          }
        ) cfg.boxes
        // {
          approval.serviceConfig = {
            # Box users present the same peer UIDs without sharing the host's group database; peer UID remains the boundary.
            ExecStartPost =
              let
                openSocket = pkgs.writeShellScript "approval-open-box-socket" ''
                  for attempt in {1..50}; do
                    if [ -S ${approvalSocket}/request.sock ]; then
                      ${pkgs.coreutils}/bin/chmod 0666 ${approvalSocket}/request.sock
                      exit 0
                    fi
                    ${pkgs.coreutils}/bin/sleep 0.1
                  done
                  exit 1
                '';
              in
              "${openSocket}";
            RuntimeDirectoryMode = "0755";
          };
        };
      tmpfiles.rules = [
        "d ${approvalSocket} 0755 root root - -"
      ]
      ++ map (box: "d ${box.storageRoot}/me 0755 root root - -") (lib.attrValues cfg.boxes);
    };
  };
}
