{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  cardType = lib.types.submodule (
    { config, ... }:
    {
      options = {
        coreLimit = lib.mkOption {
          default = null;
          type = lib.types.nullOr lib.types.int;
          description = "A fixed core temperature limit in degrees Celsius, or null to use the driver's reported limit.";
        };
        deviceFiles = lib.mkOption {
          default = [ ];
          type = lib.types.listOf lib.types.str;
          description = "Device nodes belonging to this card alone, excluding NVIDIA's shared control nodes.";
        };
        driver = lib.mkOption {
          default = "nvidia";
          type = lib.types.enum [
            "amdgpu"
            "i915"
            "nvidia"
          ];
          description = "The kernel driver family through which the card is used and monitored.";
        };
        expectMemory = lib.mkOption {
          default = config.driver == "nvidia";
          type = lib.types.bool;
          description = "Whether loss of the memory temperature sensor must raise an alert.";
        };
        memoryLimit = lib.mkOption {
          default = null;
          type = lib.types.nullOr lib.types.int;
          description = "A fixed memory temperature limit in degrees Celsius, or null to use the driver's reported limit.";
        };
        out = lib.mkOption {
          default = false;
          type = lib.types.bool;
          description = "Whether the card is intentionally absent and all work requiring it must stay off.";
        };
        pciAddress = lib.mkOption {
          type = lib.types.str;
          description = "The card's PCI bus address, with an optional PCI domain.";
        };
        roles = lib.mkOption {
          type = lib.types.nonEmptyListOf (
            lib.types.enum [
              "desktop"
              "helper"
              "main"
              "transcoding"
            ]
          );
          description = "The fleet jobs for which this card is available.";
        };
      };
    }
  );

  cfg = config.homelab.gpu;
  allCards = lib.attrValues cfg.cards;
  activeCards = lib.filterAttrs (_: card: !card.out) cfg.cards;
  activeCardList = lib.attrValues activeCards;
  configuredFor = role: lib.filter (card: lib.elem role card.roles) allCards;
  activeFor = role: lib.filter (card: lib.elem role card.roles) activeCardList;
  configuredMain = configuredFor "main" != [ ];
  configuredHelper = configuredFor "helper" != [ ];
  configuredNvidia = lib.any (card: card.driver == "nvidia") allCards;
  mainCards = activeFor "main";
  helperCards = activeFor "helper";
  nvidiaCards = lib.filter (card: card.driver == "nvidia") activeCardList;
  hasNvidia = nvidiaCards != [ ];
  # The NVIDIA module comes with its package; the others are the kernel's own.
  kernelDrivers = lib.unique (
    map (card: card.driver) (lib.filter (card: card.driver != "nvidia") activeCardList)
  );

  withControlDevices =
    card:
    card.deviceFiles
    ++ lib.optionals (card.driver == "nvidia") [
      "/dev/nvidia-uvm"
      "/dev/nvidia-uvm-tools"
      "/dev/nvidiactl"
    ];
  devicesFor = cards: lib.unique (lib.concatMap withControlDevices cards);
  allNvidiaDevices = devicesFor nvidiaCards;
  mainDevices = devicesFor mainCards;
  helperDevices = devicesFor helperCards;

  # The converted cards' fuse still locks the P2P mailbox. Opening it lets the stock driver decide P2P itself;
  # forcing P2P with the mailbox locked sends peer copies into host memory.
  peerToPeerPatch = pkgs.writeText "gpu-unlock-peer-to-peer.patch" ''
    diff --git a/kernel/gpu_unlock/recipes.c b/kernel/gpu_unlock/recipes.c
    index 13ea5e3..8edd3f1 100644
    --- a/kernel/gpu_unlock/recipes.c
    +++ b/kernel/gpu_unlock/recipes.c
    @@ -607,6 +607,7 @@ static const struct gu_family ga100_hbm = {
     	.vram = GU_VRAM_HBM,
     	.fuse = &ga100_fuse,
     	.privileged = GU_WRITE_TABLE(ga100_hbm_access),
    +	.p2p = true,
     	.fw = &ga100_fw,
     	.booter = &sec2_ga100,
     	.loader = GU_FW_LOADER,
  '';

  peerUnlock = config.boot.kernelPackages.gpu-unlock.overrideAttrs (old: {
    version = "3.0.0-beta-unstable-2026-12-02";
    src = pkgs.fetchFromGitHub {
      owner = "Zagitta";
      repo = "gpu-unlock";
      # pinned: https://github.com/Zagitta/gpu-unlock/commits/3.0.0-beta
      rev = "9c121fc27ff3f1df7f624fba2abf4d2bb7048e49";
      hash = "sha256-OsqQhQpnp9GgVnXcNLUW0G8KPSgMbveW1Uq46xEkKY8=";
    };
    patches = (old.patches or [ ]) ++ [ peerToPeerPatch ];
  });

  helperUnlock = config.boot.kernelPackages.gpu-unlock.overrideAttrs (_: {
    version = "2.0.0-pr378";
    src = pkgs.fetchFromGitHub {
      owner = "Zagitta";
      repo = "gpu-unlock";
      # pinned: https://github.com/Zagitta/gpu-unlock/pull/378
      rev = "a3777e72df018a04bbd0a8eaf0e57026f226934e";
      hash = "sha256-TasmvS+X2wP25l/gqtn+SpN3Ba3XdHPSXgW8h9J3hZk=";
    };
  });

  unlockPackages =
    lib.optional (mainCards != [ ]) peerUnlock ++ lib.optional (helperCards != [ ]) helperUnlock;

  checker = pkgs.homelab.cmp-check or null;
  gpuTemps = pkgs.homelab.gpu-temps or null;
  gpuLock = config.homelab.gpuLock or null;
in
{
  imports = [
    ../matrix-alerts
    inputs.nvidia-pstated.nixosModules.default
  ];

  options.homelab.gpu = {
    cards = lib.mkOption {
      default = { };
      type = lib.types.attrsOf cardType;
      description = "The host's cards, their jobs and the facts needed by card-dependent services and alerts.";
    };
    deviceFiles = lib.mkOption {
      readOnly = true;
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      description = "Device nodes for each present card, including NVIDIA control nodes; consumers bind only those existing at start.";
    };
  };

  config = {
    assertions = [
      {
        assertion = lib.all (card: card.out || card.deviceFiles != [ ]) allCards;
        message = "homelab.gpu.cards: every present card needs its own device files for missing-card conditions.";
      }
      {
        assertion = configuredFor "main" == [ ] || configuredFor "helper" == [ ];
        message = "homelab.gpu.cards: the main and helper unlocks cannot be installed on the same host.";
      }
    ];

    boot = {
      extraModprobeConfig = lib.mkIf (unlockPackages != [ ]) ''
        options gpu_unlock targets=all
      '';
      extraModulePackages = unlockPackages;
      kernelModules = kernelDrivers;
      # The helper card's memory sensor is read through BAR0, which strict /dev/mem refuses after the driver claims it.
      kernelParams = lib.optional (helperCards != [ ]) "iomem=relaxed";
    };

    environment.systemPackages = lib.optional (gpuTemps != null) gpuTemps;

    hardware = {
      firmware = map (package: package.firmware) unlockPackages;
      # Programs look for the driver's libraries in /run/opengl-driver, also on a machine without a screen.
      graphics.enable = lib.mkIf hasNvidia true;
      nvidia = {
        nvidiaPersistenced = hasNvidia;
        # The channel's default package is already the unpatched open production driver.
        open = lib.mkIf hasNvidia true;
      };
    };

    homelab = {
      alerts.cards = lib.mapAttrs (_: card: {
        inherit (card)
          coreLimit
          driver
          expectMemory
          memoryLimit
          out
          pciAddress
          ;
      }) cfg.cards;
      gpu.deviceFiles = lib.mapAttrs (_: withControlDevices) activeCards;
    };

    services = {
      # The mining card never leaves its full clocks by itself: about 60 W idle, 13 W with this. It goes down after 30 seconds
      # without work.
      nvidia-pstated = lib.mkIf (helperCards != [ ]) {
        enable = true;
        iterationsBeforeSwitch = 30;
        sleepInterval = 1000;
      };

      xserver.videoDrivers = lib.mkIf hasNvidia [ "nvidia" ];
    };

    systemd.services = {
      cmp-check = lib.mkIf (configuredHelper && checker != null) {
        description = "Verify ten seconds of real work on the helper card";
        enable = helperCards != [ ];
        environment = {
          CMP_DRIVER = config.hardware.nvidia.package.version;
          CMP_EXPECTED_GPUS = toString (lib.length helperCards);
          CMP_MODEL = "90HX";
        };
        path = [
          (lib.getBin config.hardware.nvidia.package)
          pkgs.util-linux
        ];
        restartTriggers = [
          checker
          config.hardware.nvidia.package
        ]
        ++ unlockPackages;
        # The unlock goes on applying for some seconds after the driver has the card, and a check made meanwhile fails a
        # good one. A card that is really wrong still fails every try, and then alerts.
        startLimitBurst = 4;
        startLimitIntervalSec = 3600;
        serviceConfig = {
          ExecStart = lib.escapeShellArgs (
            lib.optionals (gpuLock != null) [
              (lib.getExe' pkgs.util-linux "flock")
              "--no-fork"
              gpuLock
            ]
            ++ [ (lib.getExe checker) ]
          );
          Group = "cmp-check";
          RemainAfterExit = true;
          Restart = "on-failure";
          RestartSec = 30;
          TimeoutStartSec = "15min";
          Type = "oneshot";
          User = "cmp-check";
        };
        unitConfig = lib.mkIf (helperDevices != [ ]) {
          ConditionPathExists = helperDevices;
        };
        wantedBy = [ "multi-user.target" ];
      };

      gpu-bar-fit = lib.mkIf configuredMain {
        before = [
          "systemd-modules-load.service"
          "systemd-udev-trigger.service"
        ];
        description = "Fit both compute cards' memory windows before the driver loads";
        enable = mainCards != [ ];
        path = [ pkgs.pciutils ];
        restartIfChanged = false;
        # A root port's window also holds BAR3 and aligns to BAR1's size, so removing and rescanning it makes the
        # kernel allocate both windows afresh; resource1_resize refuses a BAR it never placed.
        script = ''
          for dev in /sys/bus/pci/devices/*; do
            [ "$(cat "$dev/vendor")" = 0x10de ] && [ "$(cat "$dev/device")" = 0x20b5 ] || continue
            card=''${dev##*/}
            for entry in 0 1 2; do
              register=ECAP_REBAR+$(printf %x $((8 + 8 * entry))).l
              if [ $((0x$(setpci -s "$card" "$register") & 7)) = 1 ]; then
                # tuned: A100 80GB cards use a 32 GB BAR1; two 64 GB requests leave no aligned room in the 256 GB window.
                setpci -s "$card" "$register"=00000f00:00003f00
              fi
            done
            port=$(readlink -f "$dev/..")
            [ -e "$port/remove" ] && echo 1 > "$port/remove"
          done
          echo 1 > /sys/bus/pci/rescan
        '';
        serviceConfig = {
          RemainAfterExit = true;
          Type = "oneshot";
        };
        unitConfig = {
          ConditionPathExists = "!/sys/module/nvidia";
          DefaultDependencies = false;
        };
        wantedBy = [ "sysinit.target" ];
      };

      gpu-fans = lib.mkIf configuredHelper {
        enable = helperCards != [ ];
        unitConfig = lib.mkIf (helperDevices != [ ]) {
          ConditionPathExists = helperDevices;
        };
      };

      gpu-fans-uno = lib.mkIf configuredMain {
        enable = mainCards != [ ];
        unitConfig = lib.mkIf (mainDevices != [ ]) {
          ConditionPathExists = mainDevices;
        };
      };

      # The unlock needs the card before the driver takes it. A modprobe rule loses that race: udev and other modules pull the driver
      # in past it.
      gpu-unlock = lib.mkIf (unlockPackages != [ ]) {
        after = [ "gpu-bar-fit.service" ];
        before = [
          "systemd-modules-load.service"
          "systemd-udev-trigger.service"
        ];
        description = "Unlock the compute cards before their driver loads";
        restartIfChanged = false;
        serviceConfig = {
          ExecStart = "${pkgs.kmod}/bin/modprobe gpu_unlock";
          RemainAfterExit = true;
          Type = "oneshot";
        };
        unitConfig = {
          ConditionPathExists = "!/sys/module/nvidia";
          DefaultDependencies = false;
        };
        wantedBy = [ "sysinit.target" ];
      };

      llama-swap = lib.mkIf configuredHelper {
        enable = helperCards != [ ];
        unitConfig = lib.mkIf (helperDevices != [ ]) {
          ConditionPathExists = helperDevices;
        };
      };

      nvidia-container-toolkit-cdi-generator =
        lib.mkIf (configuredNvidia && config.hardware.nvidia-container-toolkit.enable)
          {
            enable = hasNvidia;
            unitConfig = lib.mkIf (allNvidiaDevices != [ ]) {
              ConditionPathExists = allNvidiaDevices;
            };
          };

      # udev makes the cards' nodes after the driver has loaded. A unit whose condition looks before that is skipped for good.
      nvidia-device-files = lib.mkIf hasNvidia {
        after = [ "systemd-modules-load.service" ];
        before = [
          "cmp-check.service"
          "gpu-fans-uno.service"
          "gpu-fans.service"
          "llama-swap.service"
          "nvidia-container-toolkit-cdi-generator.service"
          "nvidia-persistenced.service"
          "nvidia-pstated.service"
          "podman-main-model.service"
        ];
        description = "Wait for the NVIDIA cards' device files";
        serviceConfig = {
          ExecStart = "${config.systemd.package}/bin/udevadm settle";
          RemainAfterExit = true;
          Type = "oneshot";
        };
        wantedBy = [ "multi-user.target" ];
      };

      nvidia-persistenced = lib.mkIf hasNvidia {
        unitConfig.ConditionPathExists = allNvidiaDevices;
      };

      nvidia-pstated = lib.mkIf (helperCards != [ ]) {
        unitConfig.ConditionPathExists = helperDevices;
      };

      podman-main-model = lib.mkIf configuredMain {
        enable = mainCards != [ ];
        unitConfig = lib.mkIf (mainDevices != [ ]) {
          ConditionPathExists = mainDevices;
        };
      };
    };

    users = lib.mkIf (helperCards != [ ] && checker != null) {
      groups.cmp-check = { };
      users.cmp-check = {
        group = "cmp-check";
        isSystemUser = true;
      };
    };
  };
}
