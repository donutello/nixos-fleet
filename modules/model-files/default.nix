{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.modelFiles;

  artifactType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        allowPatterns = lib.mkOption {
          default = [ ];
          description = "Snapshot path patterns to include. An empty list fetches the whole snapshot.";
          type = lib.types.listOf lib.types.str;
        };
        consumers = lib.mkOption {
          default = [ ];
          description = ''
            Systemd service names that require this artifact. Each consumer is ordered after its prefetch and is not
            started when the fetch fails.
          '';
          type = lib.types.listOf lib.types.str;
        };
        files = lib.mkOption {
          default = [ ];
          description = ''
            Repository-relative files to fetch individually. An empty list fetches a snapshot instead.
          '';
          type = lib.types.listOf lib.types.str;
        };
        gated = lib.mkOption {
          default = false;
          description = "Whether this artifact requires the configured fetch token.";
          type = lib.types.bool;
        };
        path = lib.mkOption {
          default = "${cfg.directory}/${name}/current";
          description = "The stable path through which consumers read the published artifact.";
          readOnly = true;
          type = lib.types.str;
        };
        repo = lib.mkOption {
          description = "The Hub repository ID, without a URL or revision.";
          type = lib.types.str;
        };
        repoType = lib.mkOption {
          default = "model";
          type = lib.types.enum [
            "model"
            "dataset"
            "space"
            "kernel"
          ];
        };
        revision = lib.mkOption {
          description = "The immutable full 40-character lowercase commit ID.";
          type = lib.types.strMatching "[0-9a-f]{40}";
        };
      };
    }
  );

  artifactNames = lib.attrNames cfg.artifacts;
  instanceName = name: "model-files-prefetch@${name}.service";

  registryJson = pkgs.writeText "model-files-registry.json" (
    builtins.toJSON {
      inherit (cfg) artifacts directory endpoint;
    }
  );

  pythonEnvironment = pkgs.python3.withPackages (python: [ python.huggingface-hub ]);

  prefetchCommand = pkgs.writeShellApplication {
    name = "prefetch-model-files";
    text = ''
      ${lib.optionalString (cfg.tokenFile != null) ''
        export MODEL_FILES_TOKEN_FILE=${lib.escapeShellArg cfg.tokenFile}
      ''}
      exec ${pythonEnvironment}/bin/python3 ${./fetch.py} --registry ${registryJson} "$@"
    '';
  };

  artifactUnits = lib.listToAttrs (
    map (name: {
      name = "model-files-prefetch@${name}";
      value = {
        after = [ "network-online.target" ];
        before = [ "model-files-prefetch.target" ];
        restartTriggers = [ registryJson ];
        unitConfig.RequiresMountsFor = [ cfg.directory ];
        script = ''
          exec ${prefetchCommand}/bin/prefetch-model-files ${lib.escapeShellArg name}
        '';
        serviceConfig = {
          CapabilityBoundingSet = "";
          LockPersonality = true;
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectControlGroups = true;
          ProtectHome = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectSystem = "strict";
          ReadWritePaths = [ cfg.directory ];
          RemainAfterExit = true;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
          ];
          RestrictSUIDSGID = true;
          Type = "oneshot";
          UMask = "0022";
        };
        wants = [ "network-online.target" ];
      };
    }) artifactNames
  );

  consumerPairs = lib.flatten (
    lib.mapAttrsToList (
      name: artifact:
      map (consumer: {
        inherit consumer;
        unit = instanceName name;
      }) artifact.consumers
    ) cfg.artifacts
  );

  consumerUnits = lib.foldl' (
    units:
    { consumer, unit }:
    let
      # Named as units are elsewhere, but systemd.services takes the name without its ending.
      pair = {
        consumer = lib.removeSuffix ".service" consumer;
        inherit unit;
      };
    in
    units
    // {
      ${pair.consumer} = {
        after = (lib.attrByPath [ pair.consumer "after" ] [ ] units) ++ [ pair.unit ];
        requires = (lib.attrByPath [ pair.consumer "requires" ] [ ] units) ++ [ pair.unit ];
      };
    }
  ) { } consumerPairs;
in
{
  options.homelab.modelFiles = {
    artifacts = lib.mkOption {
      default = { };
      description = "Immutable file and snapshot artifacts shared by the model services on this host.";
      type = lib.types.attrsOf artifactType;
    };
    directory = lib.mkOption {
      default = "/var/lib/model-files";
      description = "Persistent on-disk artifact storage, outside the Nix store.";
      type = lib.types.str;
    };
    endpoint = lib.mkOption {
      # A mirror also becomes a recipient of gated-download tokens, so only a verified endpoint belongs here.
      default = "https://huggingface.co";
      description = "The Hub API endpoint used for metadata and downloads.";
      type = lib.types.str;
    };
    tokenFile = lib.mkOption {
      default = null;
      description = ''
        An optional agenix secret path used only for gated artifacts. It contains either a bare Hub token or an
        HF_TOKEN assignment. The token value never enters the Nix store or a command line.
      '';
      type = lib.types.nullOr lib.types.str;
    };
  };

  config = {
    assertions = [
      {
        assertion = lib.hasPrefix "/" cfg.directory && cfg.directory != "/";
        message = "homelab.modelFiles.directory must be an absolute, non-root directory.";
      }
      {
        assertion =
          cfg.tokenFile != null || !(lib.any (artifact: artifact.gated) (lib.attrValues cfg.artifacts));
        message = "homelab.modelFiles.tokenFile is required when an artifact is gated.";
      }
      {
        assertion = lib.all (name: (builtins.match "[a-z0-9]+(-[a-z0-9]+)*" name) != null) artifactNames;
        message = "Every homelab.modelFiles.artifacts name must be kebab-case.";
      }
    ]
    ++ lib.mapAttrsToList (name: artifact: {
      assertion = artifact.files == [ ] || artifact.allowPatterns == [ ];
      message = "homelab.modelFiles.artifacts.${name} cannot combine individual files with snapshot patterns.";
    }) cfg.artifacts;

    environment.systemPackages = [ prefetchCommand ];

    systemd = {
      services = artifactUnits // consumerUnits;

      targets.model-files-prefetch = {
        wantedBy = [ "multi-user.target" ];
        wants = map instanceName artifactNames;
      };

      tmpfiles.rules = [ "d ${cfg.directory} 0755 root root -" ];
    };
  };
}
