{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.gpuDesktop;
  containerName = cfg.host;
  innerSystems = inputs.self.nixosConfigurations or { };
  inner = innerSystems.${cfg.host} or null;
  card = config.homelab.gpu.cards.${cfg.card} or null;
  cardActive = card != null && !card.out;
  run = cardActive && inner != null;
  cardDevices = if cardActive then config.homelab.gpu.deviceFiles.${cfg.card} or [ ] else [ ];

  deviceDirectories = [
    "/dev/input"
    "/dev/snd"
  ];
  fixedDeviceNodes = [
    "/dev/ntsync"
    "/dev/uinput"
  ];
  deviceGroups = [
    "char-alsa"
    "char-input"
  ];
  boundPaths = cardDevices ++ deviceDirectories ++ fixedDeviceNodes;

  # nspawn hash-shortens an overlong veth name, retaining this prefix; the filter cannot rely on its full name.
  interface = "ve-${containerName}";
  interfacePattern =
    if builtins.stringLength interface < 16 then interface else "${builtins.substring 0 11 interface}*";
in
{
  imports = [ ../gpu-drivers-and-unlock ];

  options.homelab.gpuDesktop = {
    address = lib.mkOption {
      type = lib.types.str;
      description = "IPv4 address assigned to the desktop end of the container's private veth link.";
    };
    card = lib.mkOption {
      type = lib.types.str;
      description = ''
        Attribute name of the desktop card in homelab.gpu.cards. The card inventory supplies its device nodes, and
        its out switch removes this container until the card returns.
      '';
    };
    cpuWeight = lib.mkOption {
      type = lib.types.ints.between 101 10000;
      description = "CPU weight for the whole desktop, above the default weight of 100 used by ordinary services.";
    };
    externalInterface = lib.mkOption {
      default = "lan0";
      type = lib.types.str;
      description = "Host interface through which the desktop's forwarded traffic leaves the server.";
    };
    host = lib.mkOption {
      type = lib.types.str;
      description = "Name of the fleet host whose evaluated NixOS system boots inside the container.";
    };
    hostAddress = lib.mkOption {
      type = lib.types.str;
      description = "IPv4 address assigned to the host end of the container's private veth link and used for DNS.";
    };
    memoryHigh = lib.mkOption {
      type = lib.types.str;
      description = "systemd MemoryHigh value for the whole desktop payload.";
    };
    memoryMax = lib.mkOption {
      type = lib.types.str;
      description = "systemd MemoryMax value for the whole desktop payload.";
    };
  };

  config = {
    assertions = [
      {
        assertion = inner != null;
        message = "homelab.gpuDesktop.host must name a host in the fleet flake's nixosConfigurations.";
      }
      {
        assertion = inner == null || inner.config.boot.isContainer || inner.config.boot.isNspawnContainer;
        message = "The inner gpu-desktop host must declare its NixOS container boot mode in its own configuration.";
      }
      {
        assertion = inner == null || lib.elem cfg.hostAddress inner.config.networking.nameservers;
        message = "The inner gpu-desktop host must list the server's hostAddress among its nameservers.";
      }
      {
        assertion = card != null;
        message = "homelab.gpuDesktop.card must name a card in homelab.gpu.cards.";
      }
      {
        assertion = card == null || lib.elem "desktop" card.roles;
        message = "homelab.gpuDesktop.card must have the desktop role.";
      }
    ];

    boot = {
      kernelModules = [
        "ntsync"
        "uinput"
      ];
    };

    # Steam makes the pad a game sees through uinput. The guest's user needs the same group, and NixOS reserves it no
    # number, so server and guest both pin this one.
    hardware.uinput.enable = lib.mkIf run true;
    users.groups.uinput = lib.mkIf run { gid = 380; };

    # A game opens its pad itself, and the server's grant to whoever sits at it doesn't reach the container's user.
    services.udev.extraRules = lib.mkIf run ''
      SUBSYSTEM=="input", ENV{ID_INPUT_JOYSTICK}=="1", MODE="0666"
    '';

    containers = lib.mkIf run {
      ${containerName} = {
        # greetd locks its memory, since passwords pass through it, and exits where it may not.
        additionalCapabilities = [ "CAP_IPC_LOCK" ];

        allowedDevices =
          map (node: {
            inherit node;
            modifier = "rw";
          }) (cardDevices ++ fixedDeviceNodes)
          ++ map (node: {
            inherit node;
            modifier = "rw";
          }) deviceGroups;

        # Only an explicit unit operation may change its running state; activation neither starts nor restarts it.
        autoStart = false;

        bindMounts =
          lib.genAttrs boundPaths (path: {
            hostPath = path;
            isReadOnly = false;
          })
          // {
            # No udevd runs inside, and without the host's records no program knows a keyboard or sound card for one.
            "/run/udev" = {
              hostPath = "/run/udev";
              isReadOnly = true;
            };
          };

        inherit (cfg) hostAddress;
        localAddress = cfg.address;
        path = inner.config.system.build.toplevel;
        privateNetwork = true;

        # Device-node ownership requires shared user IDs, so root inside is root to the host's kernel. This risk is
        # accepted; the inner system must keep games and its ordinary user unprivileged.
        privateUsers = "no";
        restartIfChanged = false;
      };
    };

    networking = lib.mkIf run {
      nat = {
        enable = true;
        inherit (cfg) externalInterface;
        internalIPs = [ "${cfg.address}/32" ];
      };

      # The host's own firewall drops what it doesn't know, whatever the table below accepts.
      firewall.extraInputRules = ''
        ip saddr ${cfg.address} ip daddr ${cfg.hostAddress} meta l4proto { tcp, udp } th dport 53 accept
      '';
      nftables.tables."gpu-desktop" = {
        content = ''
          chain input {
            type filter hook input priority filter; policy accept;
            iifname "${interfacePattern}" ct state { established, related } accept
            iifname "${interfacePattern}" tcp dport 53 accept
            iifname "${interfacePattern}" udp dport 53 accept
            iifname "${interfacePattern}" drop
          }
        '';
        family = "inet";
      };
    };

    services.dnsmasq = lib.mkIf run {
      enable = true;
      # The desktop asks its own link address, while the host's resolver remains the only upstream.
      resolveLocalQueries = false;
      settings = {
        # The veth address can appear long after dnsmasq starts, when the desktop is started by hand.
        bind-dynamic = true;
        listen-address = [ cfg.hostAddress ];
        # The host's second resolver is only for when the first is silent; it knows nothing of the router's VPN.
        strict-order = true;
      };
    };

    systemd.services = lib.mkIf run {
      # A blanked LCD draws what a lit one does: with the desktop stopped, the console must put the monitor to sleep.
      "console-screen-standby" = {
        after = [ "getty@tty1.service" ];
        description = "Let the server's text console put its monitor on standby";
        environment.TERM = "linux";
        script = ''
          ${pkgs.util-linux}/bin/setterm --blank 2 --powersave powerdown --powerdown 2 < /dev/tty1 > /dev/tty1
        '';
        serviceConfig.Type = "oneshot";
        wantedBy = [ "multi-user.target" ];
      };

      "container@${containerName}" = {
        serviceConfig = {
          CPUWeight = cfg.cpuWeight;
          MemoryHigh = cfg.memoryHigh;
          MemoryMax = cfg.memoryMax;
          MemorySwapMax = 0;
        };

        # An absent device makes a manual start a clean skip instead of a failed nspawn restart loop.
        unitConfig.ConditionPathExists = boundPaths;
      };

      # The host's text console hears the desktop's keyboard too: Ctrl+Alt+Del there restarts the server, and a password
      # typed inside would land in the host's login prompt. A unit of its own, since the container's may open no console.
      "console-keyboard-off" = {
        before = [ "container@${containerName}.service" ];
        description = "Keep the server's text console deaf while the desktop runs";
        requiredBy = [ "container@${containerName}.service" ];
        serviceConfig = {
          ExecStart = "${pkgs.kbd}/bin/kbd_mode --disable --force --console=/dev/tty0";
          ExecStop = "${pkgs.kbd}/bin/kbd_mode --unicode --force --console=/dev/tty0";
          RemainAfterExit = true;
          Type = "oneshot";
        };
        unitConfig.StopWhenUnneeded = true;
      };

      # What is plugged in while the desktop runs: the host hears of it, and the desktop's own network doesn't.
      "desktop-hotplug-relay" = {
        after = [ "container@${containerName}.service" ];
        bindsTo = [ "container@${containerName}.service" ];
        description = "Tell the desktop about newly plugged devices";
        path = [ pkgs.systemd ];
        script = ''
          exec ${pkgs.python3}/bin/python3 ${./hotplug-relay.py} "$(machinectl show ${containerName} --property=Leader --value)"
        '';
        serviceConfig.Restart = "on-failure";
        wantedBy = [ "container@${containerName}.service" ];
      };
    };
  };
}
