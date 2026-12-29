{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.projectCi;
  containerName = "project-ci";
  # A multiple of 65536, which nspawn demands before it takes ownership of a root's files.
  uidBase = 131072;
  podmanSocket = "unix:///run/podman/podman.sock";

  # The host's Nix store and daemon, as every Forgejo job sees them: a check that uses them downloads and builds only what
  # the host lacks. A workflow asks for them with --store unix:///host-daemon/socket?root=/host.
  hostNix = {
    "/nix/store" = "/host/nix/store:ro";
    "/nix/var/nix/daemon-socket" = "/host-daemon";
  };

  githubRunners = lib.flatten (
    lib.mapAttrsToList (
      person: repositories:
      lib.mapAttrsToList (repository: repositoryConfig: {
        inherit person repository;
        instanceName = "github-${person}-${repository}";
        secretName = "project-ci-github-${person}-${repository}";
        inherit (repositoryConfig) url;
        workDir = "/var/lib/project-ci-github/${person}-${repository}/work";
      }) repositories
    ) cfg.github
  );

  secretSettings = name: {
    file = secrets + "/${config.networking.hostName}/${name}.age";
    # A fixed outer user-namespace base maps this numeric owner to container root and to no other container user.
    group = toString uidBase;
    mode = "0400";
    owner = toString uidBase;
  };

  forgejoAgeSecrets = lib.mapAttrs' (
    person: _:
    let
      name = "project-ci-forgejo-${person}";
    in
    lib.nameValuePair name (secretSettings name)
  ) cfg.forgejo;

  githubAgeSecrets = lib.listToAttrs (
    map (runner: lib.nameValuePair runner.secretName (secretSettings runner.secretName)) githubRunners
  );

  secretNames = lib.attrNames (forgejoAgeSecrets // githubAgeSecrets);

  # GitHub has no volume allow-list, so its Docker entry point admits only the runner's own work directory and the
  # immutable tool store, and refuses options that could escape the job container.
  dockerGuard =
    workDir:
    pkgs.writeScriptBin "docker" ''
      #!${pkgs.python3}/bin/python3
      import os
      import re
      import sys

      WORK_DIR = os.path.realpath(${builtins.toJSON workDir})
      arguments = sys.argv[1:]


      def refuse(message):
          print(f"project-ci: refused Docker options: {message}", file=sys.stderr)
          raise SystemExit(1)


      def allowed_source(source):
          resolved = os.path.realpath(source)
          own_checkout = os.path.isabs(source) and os.path.commonpath([WORK_DIR, resolved]) == WORK_DIR
          tool_store = resolved == "/nix/store" or resolved.startswith("/nix/store/")
          return own_checkout or tool_store


      def check_volume(specification):
          source = specification.split(":", 1)[0]
          if not allowed_source(source):
              refuse(f"volume source {source!r} is outside this runner's work directory")


      def check_mount(specification):
          fields = {}
          for field in specification.split(","):
              key, separator, value = field.partition("=")
              if separator:
                  fields[key] = value
          kind = fields.get("type", "volume")
          if kind == "tmpfs":
              return
          if kind != "bind":
              refuse("only bind mounts from the runner's work directory and tmpfs mounts are allowed")
          source = fields.get("source", fields.get("src", ""))
          if not allowed_source(source):
              refuse(f"mount source {source!r} is outside this runner's work directory")


      commands = [index for index, value in enumerate(arguments) if value in {"create", "run"}]
      if commands:
          index = commands[0] + 1
          while index < len(arguments):
              argument = arguments[index]
              if argument == "--" or not argument.startswith("-"):
                  break

              key, separator, inline_value = argument.partition("=")
              cluster = re.fullmatch(r"-[^-].+", key)
              if cluster and not re.fullmatch(r"-([ditPq]+|[acehlmpuvw].+)", key):
                  refuse(f"{key}: write the short options apart")
              # Any other flag takes a value, and one that looks like a flag is refused: the two readings can't differ then.
              takes_value = not cluster and key not in {
                  "-P",
                  "-d",
                  "-i",
                  "-q",
                  "-t",
                  "--detach",
                  "--init",
                  "--interactive",
                  "--no-healthcheck",
                  "--oom-kill-disable",
                  "--privileged",
                  "--publish-all",
                  "--quiet",
                  "--read-only",
                  "--rm",
                  "--rootfs",
                  "--tty",
              }
              value = inline_value
              if takes_value and not separator:
                  index += 1
                  if index >= len(arguments):
                      refuse(f"{key} needs a value")
                  value = arguments[index]
                  if value.startswith("-"):
                      refuse(f"{key} {value}")

              if key in {
                  "--cap-add",
                  "--cgroup-parent",
                  "--device",
                  "--device-cgroup-rule",
                  "--gpus",
                  "--privileged",
                  "--rootfs",
                  "--runtime",
                  "--security-opt",
                  "--volumes-from",
              }:
                  refuse(key)
              if key in {"--cgroupns", "--ipc", "--pid", "--userns", "--uts"} and value == "host":
                  refuse(f"{key}=host")
              if key in {"--network", "--net"} and (
                  value == "host" or value.startswith("container:")
              ):
                  refuse(f"{key}={value}")
              if key in {"--volume", "-v"} and value.split(":", 1)[0] == "/var/run/docker.sock":
                  # The runner adds its socket to every job by itself; a job gets no hold of Podman, so it is left out.
                  start = index if separator else index - 1
                  del arguments[start : index + 1]
                  index = start
                  continue
              if key == "--mount":
                  check_mount(value)
              if key in {"--volume", "-v"}:
                  check_volume(value)
              elif argument.startswith("-v") and argument != "-v":
                  check_volume(argument[2:])

              index += 1

      os.execvp("podman", ["podman", *arguments])
    '';

  githubRunnerSettings = lib.listToAttrs (
    map (
      runner:
      lib.nameValuePair runner.instanceName {
        enable = true;
        extraEnvironment = {
          ACTIONS_RUNNER_REQUIRE_JOB_CONTAINER = "true";
          DOCKER_HOST = podmanSocket;
        };
        extraPackages = [
          (dockerGuard runner.workDir)
          pkgs.podman
        ];
        name = runner.instanceName;
        # Fork approval is enforced by GitHub's repository policy, not by the runner; public repositories must
        # require approval for every external contributor.
        serviceOverrides.SupplementaryGroups = [ "podman" ];
        tokenFile = config.age.secrets.${runner.secretName}.path;
        tokenType = "access";
        inherit (runner) url;
        inherit (runner) workDir;
      }
    ) githubRunners
  );

  forgejoRunnerSettings = lib.mapAttrs' (
    person: personConfig:
    let
      instanceName = "forgejo-${person}";
      secretName = "project-ci-forgejo-${person}";
    in
    lib.nameValuePair instanceName {
      enable = true;
      runtimes = {
        docker = false;
        host = false;
        podman = true;
      };
      secrets.server.connections.default.token_url = config.age.secrets.${secretName}.path;
      settings = {
        container = {
          docker_host = podmanSocket;
          force_pull = false;
          options = toString (lib.mapAttrsToList (source: target: "--volume=${source}:${target}") hostNix);
          privileged = false;
          # The runner drops every mount not listed here, the ones in options included.
          valid_volumes = lib.attrNames hostNix;
        };
        runner.labels = cfg.forgejoLabels;
        server.connections.default = {
          url = "https://git.${fleet.domain}";
          inherit (personConfig) uuid;
        };
      };
    }
  ) cfg.forgejo;

  githubUrls = map (runner: runner.url) githubRunners;
in
{
  options.homelab.projectCi = {
    cpuQuota = lib.mkOption {
      description = "The outer CI container's systemd CPUQuota value.";
      type = lib.types.str;
    };
    externalInterface = lib.mkOption {
      description = "The host interface through which CI job containers reach outside networks.";
      type = lib.types.str;
    };
    forgejo = lib.mkOption {
      description = ''
        One user-scoped Forgejo runner identity per person in fleet.people. Forgejo issues it, so a person has none
        until the forge runs and they have signed in. The matching
        project-ci-forgejo-<person>.age file contains only the runner's bare token; its UUID is public configuration.
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.uuid = lib.mkOption {
            description = "The UUID issued with this person's user-scoped Forgejo runner token.";
            type = lib.types.strMatching "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}";
          };
        }
      );
    };
    forgejoLabels = lib.mkOption {
      description = ''
        Forgejo runs-on labels, each selecting a digest-pinned OCI image with :docker://. Host labels are deliberately
        not representable, so every Forgejo job runs in a new Podman container.
      '';
      type = lib.types.nonEmptyListOf (
        lib.types.strMatching "[^[:space:]]+:docker://[^[:space:]]+@sha256:[0-9a-f]{64}"
      );
    };
    github = lib.mkOption {
      default = { };
      description = ''
        Repository-level GitHub runners as github.<person>.<repository>.url. Each URL names one repository owned by
        that person. The matching project-ci-github-<person>-<repository>.age file contains a bare access token whose
        Administration permission is restricted to that repository; the runner exchanges it for registration tokens.
      '';
      type = lib.types.attrsOf (
        lib.types.attrsOf (
          lib.types.submodule {
            options.url = lib.mkOption {
              description = "The complete GitHub repository URL. Repository scope keeps unrelated repositories off this runner.";
              type = lib.types.strMatching "https://github[.]com/[^/]+/[^/]+";
            };
          }
        )
      );
    };
    hostAddress = lib.mkOption {
      description = "The bare IPv4 address of the host end of the CI container's private veth.";
      type = lib.types.str;
    };
    localAddress = lib.mkOption {
      description = "The bare IPv4 address assigned to eth0 inside the CI container.";
      type = lib.types.str;
    };
    memoryMax = lib.mkOption {
      description = "The outer CI container's systemd MemoryMax value.";
      type = lib.types.str;
    };
  };

  config = {
    age.secrets = forgejoAgeSecrets // githubAgeSecrets;

    assertions = [
      {
        assertion = lib.all (person: builtins.hasAttr person fleet.people) (lib.attrNames cfg.forgejo);
        message = "Every homelab.projectCi.forgejo entry must belong to a person in fleet.people.";
      }
      {
        assertion = lib.all (person: builtins.hasAttr person fleet.people) (lib.attrNames cfg.github);
        message = "Every homelab.projectCi.github entry must belong to a person in fleet.people.";
      }
      {
        assertion = lib.all (
          runner:
          builtins.match "[a-z0-9]+(-[a-z0-9]+)*" runner.person != null
          && builtins.match "[a-z0-9]+(-[a-z0-9]+)*" runner.repository != null
        ) githubRunners;
        message = "Project CI person and repository keys must be lowercase kebab-case.";
      }
      {
        assertion = lib.length githubUrls == lib.length (lib.unique githubUrls);
        message = "A GitHub project repository may have only one project CI runner registration.";
      }
    ];

    containers.${containerName} = {
      autoStart = true;
      allowedDevices = [
        {
          modifier = "rwm";
          node = "/dev/fuse";
        }
      ];
      bindMounts = {
        "/dev/fuse" = {
          hostPath = "/dev/fuse";
          isReadOnly = false;
        };
      }
      // lib.listToAttrs (
        map (
          name:
          let
            path = config.age.secrets.${name}.path;
          in
          lib.nameValuePair path {
            hostPath = path;
            isReadOnly = true;
          }
        ) secretNames
      );

      config = _: {
        # FUSE overlay works in the outer user namespace without relying on native unprivileged overlay mounts.
        environment.systemPackages = [ pkgs.fuse-overlayfs ];

        networking = {
          nameservers = config.networking.nameservers;
          useDHCP = false;
          # systemd-resolved cannot take over a resolv.conf copied from the host.
          useHostResolvConf = false;
        };

        services = {
          forgejo-runner.instances = forgejoRunnerSettings;
          github-runners = githubRunnerSettings;
          resolved.enable = true;
        };

        system.stateVersion = config.system.stateVersion;

        virtualisation = {
          containers.storage.settings.storage = {
            driver = "overlay";
            options.overlay.mount_program = "${pkgs.fuse-overlayfs}/bin/fuse-overlayfs";
          };
          podman = {
            enable = true;
            defaultNetwork.settings.dns_enabled = true;
            dockerCompat = true;
            dockerSocket.enable = true;
          };
        };
      };

      # Nested container networking needs both the device and its administrative capability.
      enableTun = true;
      # With a fixed first user, nspawn leaves the root's files to the host's root unless told, and nothing in the
      # container can then be written, so its activation fails.
      extraFlags = [ "--private-users-ownership=chown" ];
      inherit (cfg) hostAddress;
      inherit (cfg) localAddress;
      privateNetwork = true;
      privateUsers = uidBase;
    };

    networking.nat = {
      enable = true;
      inherit (cfg) externalInterface;
      internalInterfaces = [ "ve-${containerName}" ];
    };

    systemd.services."container@${containerName}" = {
      # A bind mount keeps showing the token it was made with, so a new one needs a new container.
      restartTriggers = map (name: config.age.secrets.${name}.file) secretNames;
      serviceConfig = {
        CPUQuota = cfg.cpuQuota;
        MemoryMax = cfg.memoryMax;
        # A runner with a job takes its whole 90 s to stop. With no longer than that for the container around it, the
        # container was killed and the switch failed.
        TimeoutStopSec = "3min";
      };
    };
  };
}
