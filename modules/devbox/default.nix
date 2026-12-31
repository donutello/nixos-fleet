{
  config,
  fleet,
  inputs,
  lib,
  modules,
  overlays,
  pkgs,
  ...
}:

let
  boxType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        address = lib.mkOption {
          type = lib.types.str;
          description = "IPv4 address of this box on its private container link.";
        };
        coldStorageRoot = lib.mkOption {
          default = "/mnt/bulk/devbox/${name}";
          type = lib.types.str;
          description = "Host directory backed by the hard-disk array, visible as /mnt/bulk in this box.";
        };
        containerName = lib.mkOption {
          default = "devbox-${name}";
          type = lib.types.str;
          description = "Declarative NixOS container name and container@ unit instance.";
        };
        hostAddress = lib.mkOption {
          type = lib.types.str;
          description = "The host's IPv4 address on this box's private container link.";
        };
        memoryMax = lib.mkOption {
          type = lib.types.str;
          description = "systemd MemoryMax value for the whole box, including its memory-backed /tmp.";
        };
        sshPort = lib.mkOption {
          type = lib.types.port;
          description = "The host's public TCP port forwarded to SSH in this box.";
        };
        storageRoot = lib.mkOption {
          default = "/var/lib/devboxes/${name}";
          type = lib.types.str;
          description = "Host root for this box's persistent home and workspace; a host may relocate it for its disks.";
        };
        uid = lib.mkOption {
          type = lib.types.ints.unsigned;
          description = "UID shared by this person's host and container accounts.";
        };
      };
    }
  );

  cfg = config.homelab.devbox;
  lockDirectory = dirOf config.homelab.gpuLock;
  gpuDeviceFiles = lib.unique (
    lib.concatMap (card: config.homelab.gpu.deviceFiles.${card} or [ ]) cfg.gpuCards
  );

  # nspawn hash-shortens an overlong veth name, retaining this prefix; filters cannot rely on its alternative name.
  interfacePattern =
    box:
    let
      interface = "ve-${box.containerName}";
    in
    if builtins.stringLength interface < 16 then interface else "${builtins.substring 0 11 interface}*";
  containerInterfacePatterns = lib.unique (lib.mapAttrsToList (_: interfacePattern) cfg.boxes);
  boxAddresses = lib.concatStringsSep ", " (lib.mapAttrsToList (_: box: box.address) cfg.boxes);
  hostAddresses = lib.concatStringsSep ", " (lib.mapAttrsToList (_: box: box.hostAddress) cfg.boxes);

  hostPorts = lib.concatMapStringsSep ", " toString cfg.hostPorts;

  nodeFlags = box: "/run/devbox/${box.containerName}.conf";

  # A box's agents look at its own host through the login that agent-readonly-ssh gives them there.
  agentsLogIn = lib.any (person: person ? agentsKey) (lib.attrValues fleet.people);

  containerModule =
    person: box:
    { ... }:
    {
      imports = [
        modules.agent-programs
        modules.gpu-job-lock
      ]
      ++ cfg.containerModules;

      # The limit sits on the host's unit for the box, so inside it `free` and the cgroup show the host's memory.
      environment.etc."devbox/memory-max".text = "${box.memoryMax}\n";

      boot.tmp = {
        cleanOnBoot = true;
        useTmpfs = true;
      };

      environment = {
        # The host daemon owns builds and the store, so a box needs neither a second daemon nor a second store.
        sessionVariables.NIX_REMOTE = "daemon";
        systemPackages = [
          config.hardware.nvidia.package.bin
          pkgs.curl
          pkgs.gnutar
          pkgs.tmux
        ];
      };

      hardware.graphics = {
        enable = true;
        # User-space libraries must match the kernel driver already loaded by the host.
        extraPackages = [ config.hardware.nvidia.package.out ];
      };

      networking = {
        defaultGateway = box.hostAddress;
        hostName = box.containerName;
        nameservers = [ box.hostAddress ];
        useHostResolvConf = false;
      };

      nix = {
        enable = true;
        daemon.enable = false;
        # The flakes of projects and templates name plain `nixpkgs`, which is the box's own locked one.
        registry.nixpkgs.flake = inputs.nixpkgs;
        settings.experimental-features = [
          "flakes"
          "nix-command"
        ];
      };

      programs.git.enable = true;

      # nix-ld also runs vendor tools and the VS Code server downloaded into the person's home.
      programs.nix-ld.enable = true;

      services.openssh = {
        enable = true;
        openFirewall = true;
        ports = [ 22 ];
        settings = {
          AllowAgentForwarding = true;
          # VS Code carries its client/server connection through dynamic TCP forwarding.
          AllowTcpForwarding = true;
          AllowUsers = [ person ];
          KbdInteractiveAuthentication = false;
          PasswordAuthentication = false;
          PermitRootLogin = "no";
          X11Forwarding = false;
        };
      };

      systemd.tmpfiles.rules = [
        "d /mnt/bulk 0755 ${person} users - -"
        "d /workspace 0755 ${person} users - -"
      ];

      system.stateVersion = "26.05";

      users = {
        mutableUsers = false;
        users.${person} = {
          createHome = true;
          extraGroups = [ "wheel" ];
          group = "users";
          home = "/home/${person}";
          isNormalUser = true;
          openssh.authorizedKeys.keys = [
            fleet.people.${person}.fleetKey
          ]
          ++ lib.optional (fleet.people.${person} ? devbox) fleet.people.${person}.devbox;
          inherit (box) uid;
          # Long jobs run as the person's user units; they must not end with the last login.
          linger = true;
        };
      };
    };
in
{
  imports = [
    ../gpu-job-lock
    ./access.nix
    ./projects.nix
    ./sites.nix
  ];

  options.homelab.devbox = {
    boxes = lib.mkOption {
      default = lib.genAttrs (lib.attrNames fleet.people) (_: { });
      type = lib.types.attrsOf boxType;
      description = "One container per person in fleet.people, with host-supplied addressing, SSH, resource and storage settings.";
    };
    hostPorts = lib.mkOption {
      default = [ ];
      type = lib.types.listOf lib.types.port;
      description = "TCP ports on their host that the boxes may reach besides DNS and the web.";
    };

    containerModules = lib.mkOption {
      default = [ ];
      type = lib.types.listOf lib.types.deferredModule;
      description = ''
        Modules imported into every box. They receive fleet, inputs and modules, plus a devbox special argument
        containing the person, user, addresses, home, workspace, cold-storage mount, GPU lock and runner, host Nix
        socket, storage roots, rules and skills.
      '';
    };
    gpuCards = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = ''
        Card names to look up in homelab.gpu.deviceFiles for every box. A card marked out, or absent at start,
        contributes no device nodes and therefore cannot prevent a box from starting.
      '';
    };
    rules = lib.mkOption {
      default = [ ];
      type = lib.types.listOf lib.types.path;
      description = "Ordered rule sources collected for the later in-container agent configuration.";
    };
    skills = lib.mkOption {
      default = { };
      type = lib.types.attrsOf lib.types.path;
      description = "Skill source files or directories by skill name, collected for installation by projects and agents.";
    };
  };

  config = {
    # Container users share the host's per-user kernel budgets because the boxes have no user namespace.
    boot.kernel.sysctl."fs.inotify.max_user_watches" = 2 * 524288;

    containers = lib.mapAttrs' (
      person: box:
      lib.nameValuePair box.containerName {
        # Permission alone: the nodes themselves are bound at each start, when it is known which cards are there.
        allowedDevices = map (node: {
          inherit node;
          modifier = "rw";
        }) gpuDeviceFiles;
        autoStart = true;
        bindMounts = {
          "/home/${person}" = {
            hostPath = "${box.storageRoot}/home";
            isReadOnly = false;
          };
          "/mnt/bulk" = {
            hostPath = box.coldStorageRoot;
            isReadOnly = false;
          };
          "${lockDirectory}" = {
            hostPath = lockDirectory;
            isReadOnly = false;
          };
          "/workspace" = {
            hostPath = "${box.storageRoot}/workspace";
            isReadOnly = false;
          };
        };
        # The box's configuration is evaluated against a fresh package set; it needs the fleet's overlays too.
        config = { ... }: {
          imports = [
            (_: {
              nixpkgs.overlays = overlays;
            })
            (containerModule person box)
          ];
        };
        # The host connects the box's network only once the box is ready, and its services need the network to get there. So it
        # is ready as soon as it runs.
        extraFlags = [ "--notify-ready=no" ];
        inherit (box) hostAddress;
        localAddress = box.address;
        privateNetwork = true;
        privateUsers = "no";
        # Agent sessions survive host switches; a changed definition takes effect at the box's next restart.
        restartIfChanged = false;
        specialArgs = {
          devbox = {
            inherit (box) address;
            coldStorage = "/mnt/bulk";
            inherit (box) coldStorageRoot;
            inherit (box) containerName;
            gpuLock = config.homelab.gpuLock;
            gpuRun = config.homelab.gpuRun;
            home = "/home/${person}";
            inherit (box) hostAddress;
            nixDaemonSocket = "/nix/var/nix/daemon-socket/socket";
            # Mounted read-only (projects.nix): it changes only through an approved command on the host.
            personalFile = "/var/lib/devbox-me/me.md";
            inherit (cfg) rules;
            inherit (cfg) skills;
            inherit (box) sshPort;
            inherit (box) storageRoot;
            inherit (box) uid;
            user = person;
            workspace = "/workspace";
          };
          inherit fleet inputs modules;
        };
      }
    ) cfg.boxes;

    networking = {
      # The host's own firewall drops what it doesn't know, whatever the table below accepts.
      firewall.extraInputRules = ''
        ip saddr { ${boxAddresses} } ip daddr { ${hostAddresses} } meta l4proto { tcp, udp } th dport 53 accept
        ${lib.optionalString (
          cfg.hostPorts != [ ]
        ) "ip saddr { ${boxAddresses} } ip daddr { ${hostAddresses} } tcp dport { ${hostPorts} } accept"}
      '';

      nat = {
        enable = true;
        externalInterface = "lan0";
        forwardPorts = lib.mapAttrsToList (_: box: {
          destination = "${box.address}:22";
          proto = "tcp";
          sourcePort = box.sshPort;
        }) cfg.boxes;
        # Selecting sources by address avoids depending on nspawn's shortened interface names.
        internalIPs = lib.mapAttrsToList (_: box: "${box.address}/32") cfg.boxes;
      };

      nftables.tables.containers = {
        content = ''
          chain input {
            type filter hook input priority filter; policy accept;
          ${lib.concatMapStrings (interface: ''
            iifname "${interface}" ct state { established, related } accept
            iifname "${interface}" tcp dport 53 accept
            iifname "${interface}" udp dport 53 accept
            iifname "${interface}" tcp dport { 80, 443 } accept
            ${lib.optionalString (
              cfg.hostPorts != [ ]
            ) ''iifname "${interface}" tcp dport { ${hostPorts} } accept''}
            ${lib.optionalString agentsLogIn ''iifname "${interface}" tcp dport 22 accept''}
            iifname "${interface}" drop
          '') containerInterfacePatterns}
          }

          # A box reaches the internet, not the home network, the other containers or the other person's box.
          chain forward {
            type filter hook forward priority filter; policy accept;
            ct state { established, related } accept
            ip saddr { ${boxAddresses} } ip daddr { 10.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } reject
          }
        '';
        family = "inet";
      };
    };

    services.dnsmasq = {
      enable = true;
      # Boxes ask their own link address, while the host's resolver remains the only upstream.
      resolveLocalQueries = false;
      settings = {
        # Address bindings work whether nspawn kept a veth's full name or replaced it with its hashed short name.
        bind-dynamic = true;
        listen-address = lib.mapAttrsToList (_: box: box.hostAddress) cfg.boxes;
        no-hosts = true;
        # The host's second resolver is only for when the first is silent; it knows nothing of the router's VPN.
        strict-order = true;
      };
    };

    systemd = {
      services = lib.mapAttrs' (
        _person: box:
        lib.nameValuePair "container@${box.containerName}" {
          preStart = lib.mkMerge [
            (lib.mkBefore "${config.systemd.package}/bin/udevadm settle")
            (lib.mkAfter ''
              # shellcheck source=/dev/null
              flags=$(. /etc/nixos-containers/${box.containerName}.conf; echo "$EXTRA_NSPAWN_FLAGS")
              for node in ${lib.escapeShellArgs gpuDeviceFiles}; do
                if [ -e "$node" ]; then
                  flags="$flags --bind=$node"
                else
                  echo "$node is missing; the box starts without it"
                fi
              done
              mkdir -p ${dirOf (nodeFlags box)}
              echo "EXTRA_NSPAWN_FLAGS=\"$flags\"" > ${nodeFlags box}
            '')
          ];
          serviceConfig = {
            # systemd reads both before every command of the unit, so nspawn gets the flags the start script wrote.
            EnvironmentFile = lib.mkForce [
              "-/etc/nixos-containers/%i.conf"
              "-${nodeFlags box}"
            ];
            # Host services keep their larger default share; equal box weights split otherwise idle cores.
            CPUWeight = 50;
            MemoryMax = box.memoryMax;
          };
        }
      ) cfg.boxes;
      tmpfiles.rules = [
        "d ${lockDirectory} 0755 root root - -"
      ]
      ++ lib.concatLists (
        lib.mapAttrsToList (person: box: [
          "d ${box.storageRoot} 0755 root root - -"
          "d ${box.storageRoot}/home 0755 ${person} users - -"
          "d ${box.storageRoot}/workspace 0755 ${person} users - -"
          "d ${box.coldStorageRoot} 0755 ${person} users - -"
        ]) cfg.boxes
      );
    };

    # Fixing both sides of each pair also makes ownership stable when a box's files move between disks.
    users.users = lib.mapAttrs (_person: box: { inherit (box) uid; }) cfg.boxes;
  };
}
