{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.pinUpdates;
  serviceName = "hermes-pin-updates";
  stateDir = "/var/lib/${serviceName}";
  user = serviceName;

  instructions = ./instructions.md;

  hermesConfig = (pkgs.formats.yaml { }).generate "pin-updates-hermes.yaml" {
    agent = {
      disabled_toolsets = [
        "memory"
        "skills"
      ];
      reasoning_effort = "medium";
    };
    gateway.platforms = { };
    mcp_servers = { };
    memory = {
      memory_enabled = false;
      user_profile_enabled = false;
    };
    model = {
      api_key = "\${UPKEEP_LLM_TOKEN}";
      base_url = fleet.inference.main.baseUrl;
      default = fleet.inference.main.model;
      provider = "custom";
    };
    plugins.enabled = [ ];
    skills.project_discovery = false;
    updates.check = false;
  };

  # A long line is no reason for a server's build to fail. W503 is off by default, but any list here replaces the defaults.
  python =
    name: file:
    pkgs.writers.writePython3Bin name {
      flakeIgnore = [
        "E501"
        "W503"
      ];
    } (builtins.readFile file);
  openProposal = python "open-proposal" ./open_proposal.py;
  runner = python "hermes-pin-updates-run" ./pin_updates.py;

  repositories = map (
    repository:
    let
      # ssh://user@host:port/owner/name.git and https://host/owner/name both name one repository, reached over HTTPS here.
      parts = builtins.match "[a-z]+://([^@/]+@)?([^/:]+)(:[0-9]+)?/(.+)" repository.url;
      host = builtins.elemAt parts 1;
      path = lib.removeSuffix ".git" (builtins.elemAt parts 3);
    in
    {
      inherit (repository) branch name;
      inherit host path;
      url = "https://${host}/${path}.git";
    }
  ) cfg.repositories;
  usesForge = lib.any (repository: repository.host != "github.com") repositories;

  settings = pkgs.writeText "pin-updates.json" (
    builtins.toJSON {
      hermesConfig = "${hermesConfig}";
      inherit (fleet.alerts) homeserver;
      instructions = "${instructions}";
      inherit repositories;
      secrets = {
        github = config.age.secrets.upkeep-github.path;
        matrix = config.age.secrets.upkeep-matrix.path;
        model = config.age.secrets.llm-upkeep.path;
      }
      // lib.optionalAttrs usesForge { forge = config.age.secrets.upkeep-forge.path; };
    }
  );
in
{
  imports = [ ../litellm-gateway ];

  options.homelab.pinUpdates.repositories = lib.mkOption {
    default = [
      {
        name = "config";
        inherit (fleet.configRepository) url;
      }
    ];
    defaultText = lib.literalExpression ''
      [
        {
          name = "config";
          inherit (fleet.configRepository) url;
        }
      ]
    '';
    description = ''
      Repositories on GitHub or on the fleet's forge scanned for pinned versions. The default covers the fleet
      configuration. Add another once the upkeep account may push branches and open pull requests there. Each repository
      gets its own proposal branch and pull request.
    '';
    type = lib.types.listOf (
      lib.types.submodule {
        options = {
          branch = lib.mkOption {
            default = "main";
            description = "The production branch from which a proposal is cut and into which its pull request asks to merge.";
            type = lib.types.str;
          };
          name = lib.mkOption {
            description = "A short local name used for the checkout and the Matrix report section.";
            type = lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*";
          };
          url = lib.mkOption {
            description = "The repository's clone URL, SSH or HTTPS; the job itself always uses HTTPS.";
            type = lib.types.str;
          };
        };
      }
    );
  };

  config = {
    age.secrets =
      lib.optionalAttrs usesForge {
        upkeep-forge = {
          file = secrets + "/${config.networking.hostName}/upkeep-forge.age";
          group = user;
          mode = "0400";
          owner = user;
        };
      }
      // {
        llm-upkeep = {
          group = user;
          mode = "0400";
          owner = user;
        };
        upkeep-github = {
          file = secrets + "/${config.networking.hostName}/upkeep-github.age";
          group = user;
          mode = "0400";
          owner = user;
        };
        upkeep-matrix = {
          file = secrets + "/${config.networking.hostName}/upkeep-matrix.age";
          group = user;
          mode = "0400";
          owner = user;
        };
      };

    assertions =
      let
        names = map (repository: repository.name) cfg.repositories;
      in
      [
        {
          assertion = cfg.repositories != [ ];
          message = "hermes-pin-updates requires at least one repository to scan.";
        }
        {
          assertion = lib.length (lib.unique names) == lib.length names;
          message = "hermes-pin-updates repository names must be unique.";
        }
      ];

    homelab.aiGateway.hostTokenOwners = [ "upkeep" ];

    systemd = {
      services.${serviceName} = {
        after = [ "network-online.target" ];
        description = "Propose newer pinned versions on branches and pull requests";
        path = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.gh
          pkgs.git
          pkgs.gnugrep
          pkgs.gnused
          pkgs.hermes-agent
          pkgs.jq
          pkgs.nix
          openProposal
        ];
        serviceConfig = {
          ExecStart = "${lib.getExe runner} ${settings}";
          Group = user;
          LockPersonality = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectClock = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectHostname = true;
          ProtectKernelLogs = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectSystem = "strict";
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
          ];
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          StateDirectory = serviceName;
          StateDirectoryMode = "0700";
          Type = "oneshot";
          UMask = "0077";
          User = user;
          WorkingDirectory = stateDir;
        };
        wants = [ "network-online.target" ];
      };

      timers.${serviceName} = {
        timerConfig = {
          OnCalendar = "Sun 06:00";
          Persistent = true;
        };
        wantedBy = [ "timers.target" ];
      };
    };

    users = {
      groups.${user} = { };
      users.${user} = {
        createHome = false;
        group = user;
        home = stateDir;
        isSystemUser = true;
        shell = "${pkgs.shadow}/bin/nologin";
      };
    };
  };
}
