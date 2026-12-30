{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  fanType = lib.types.submodule {
    options = {
      channel = lib.mkOption {
        type = lib.types.int;
        description = "The zero-based fan channel, or the hwmon fan number.";
      };
      chip = lib.mkOption {
        default = null;
        type = lib.types.nullOr lib.types.str;
        description = "An optional hwmon chip name used to disambiguate a fan.";
      };
      kind = lib.mkOption {
        type = lib.types.enum [
          "hwmon"
          "uno"
        ];
        description = "Which host fan interface supplies the tachometer reading.";
      };
    };
  };

  cardType = lib.types.submodule {
    options = {
      coreLimit = lib.mkOption {
        default = null;
        type = lib.types.nullOr lib.types.int;
        description = "A fixed core limit in degrees Celsius, or null for the driver-reported operating limit.";
      };
      driver = lib.mkOption {
        type = lib.types.enum [
          "amdgpu"
          "i915"
          "nvidia"
        ];
        description = "The kernel driver family through which the card is read.";
      };
      expectMemory = lib.mkOption {
        default = false;
        type = lib.types.bool;
        description = "Whether this card has a memory temperature sensor whose loss matters.";
      };
      fan = lib.mkOption {
        default = null;
        type = lib.types.nullOr fanType;
        description = "The host-driven fan associated with this card.";
      };
      memoryLimit = lib.mkOption {
        default = null;
        type = lib.types.nullOr lib.types.int;
        description = "A fixed memory limit in degrees Celsius, or null for the driver-reported operating limit.";
      };
      out = lib.mkOption {
        default = false;
        type = lib.types.bool;
        description = "Whether the card is intentionally absent and every check for it must be skipped.";
      };
      pciAddress = lib.mkOption {
        type = lib.types.str;
        description = "The card's stable PCI bus address, with an optional PCI domain.";
      };
    };
  };

  poolType = lib.types.submodule {
    options = {
      alertOnFill = lib.mkOption {
        default = false;
        type = lib.types.bool;
        description = "Whether the aggregate pool fill level uses the shared full-filesystem alert.";
      };
      members = lib.mkOption {
        default = { };
        type = lib.types.attrsOf (
          lib.types.submodule {
            options.device = lib.mkOption {
              type = lib.types.str;
              description = "A stable device path used to identify an expected pool member.";
            };
          }
        );
        description = "Expected members, keyed by the names that should appear in a degraded-pool alert.";
      };
      mountPoint = lib.mkOption {
        type = lib.types.str;
        description = "The pool's declared mount point.";
      };
      uuid = lib.mkOption {
        type = lib.types.str;
        description = "The external bcachefs filesystem UUID used as its sysfs directory name.";
      };
    };
  };

  cfg = config.homelab.alerts;
  needNvidia = lib.any (card: card.driver == "nvidia" && !card.out) (lib.attrValues cfg.cards);
  nvidiaPackage = config.hardware.nvidia.package.bin;
  gpuTempsPackage =
    if builtins.hasAttr "gpu-temps" (pkgs.homelab or { }) then pkgs.homelab.gpu-temps else null;

  postAlert = pkgs.writeShellApplication {
    name = "post-alert";
    runtimeInputs = [
      pkgs.bcachefs-tools
      pkgs.coreutils
      config.services.fwupd.package
      pkgs.python3
      pkgs.systemd
      pkgs.util-linux
    ]
    ++ lib.optional needNvidia nvidiaPackage
    ++ lib.optional (gpuTempsPackage != null) gpuTempsPackage;
    text = ''
      exec python3 ${./post-alert.py} \
        --homeserver ${lib.escapeShellArg fleet.alerts.homeserver} \
        --host-name ${lib.escapeShellArg config.networking.hostName} \
        --room ${lib.escapeShellArg fleet.alerts.room} \
        --state-dir /var/lib/alerts \
        --token-file ${lib.escapeShellArg config.age.secrets.alert-bot.path} \
        "$@"
    '';
  };

  smartdAlert = pkgs.writeShellApplication {
    name = "smartd-alert";
    text = ''
      exec ${postAlert}/bin/post-alert smartd
    '';
  };

  alertUnitDefaults = pkgs.runCommand "alert-unit-defaults" { } ''
    mkdir -p "$out/etc/systemd/system/service.d"
    cat > "$out/etc/systemd/system/service.d/50-alerts.conf" <<'EOF'
    [Unit]
    OnFailure=alert-failed@%n.service
    OnSuccess=alert-succeeded@%n.service
    EOF

    # An empty value does not undo the lines above; a file of the same name for one unit replaces them.
    for unit in alert-failed@.service alert-succeeded@.service; do
      mkdir -p "$out/etc/systemd/system/$unit.d"
      cat > "$out/etc/systemd/system/$unit.d/50-alerts.conf" <<'EOF'
    [Unit]
    EOF
    done
  '';

  # Services that run before the disks are mounted trigger these too. The default dependencies would then pull the
  # mounts in again, and with them the service that just ended, until systemd gives up on the mount and on the boot.
  afterBoot = {
    after = [ "sysinit.target" ];
    before = [ "shutdown.target" ];
    conflicts = [ "shutdown.target" ];
    unitConfig.DefaultDependencies = false;
  };

  declaredMounts = lib.sort lib.lessThan (
    lib.mapAttrsToList (_: fileSystem: fileSystem.mountPoint) (
      lib.filterAttrs (
        _: fileSystem: fileSystem.fsType == "bcachefs" && !(builtins.elem "noauto" fileSystem.options)
      ) config.fileSystems
    )
  );

  hardwareConfig = pkgs.writeText "alert-hardware.json" (
    builtins.toJSON {
      inherit (cfg) cards pools;
      inherit declaredMounts;
    }
  );
in
{
  options.homelab.alerts = {
    cards = lib.mkOption {
      default = { };
      type = lib.types.attrsOf cardType;
      description = "Cards whose presence, temperatures and host-driven fans this host must monitor.";
    };
    pools = lib.mkOption {
      default = { };
      type = lib.types.attrsOf poolType;
      description = "Mounted bcachefs pools with declared members and optional aggregate fill monitoring.";
    };
  };

  config = {
    age.secrets.alert-bot = {
      file = secrets + "/shared/alert-bot.age";
      group = "root";
      mode = "0400";
      owner = "root";
    };

    # SATA disks expose their temperatures through hwmon only after this interface is loaded.
    boot.kernelModules = [ "drivetemp" ];

    environment.systemPackages = [ postAlert ];

    services = {
      fwupd.enable = true;

      smartd = {
        enable = true;
        autodetect = true;
        defaults.monitored = "-a -n standby,q -s (S/../.././03|L/../01/./04) -m <nomailer> -M exec ${smartdAlert}/bin/smartd-alert";
        notifications = {
          mail.enable = false;
          test = false;
          wall.enable = false;
          x11.enable = false;
        };
      };
    };

    systemd = {
      # A global drop-in covers producers declared elsewhere; the posting templates opt out so they cannot alert on themselves.
      packages = [ alertUnitDefaults ];

      services = {
        "alert-failed@" = {
          description = "Post a failed service and the end of its journal";
          serviceConfig = {
            ExecStart = "${postAlert}/bin/post-alert unit-failed \"%i\"";
            Type = "oneshot";
          };
        }
        // afterBoot;

        alert-firmware = {
          description = "Post newly pending firmware versions";
          serviceConfig = {
            ExecStart = "${postAlert}/bin/post-alert firmware";
            Type = "oneshot";
          };
        };

        alert-hardware = {
          description = "Monitor shared hardware, filesystem and service-recovery alerts";
          serviceConfig = {
            ExecStart = "${postAlert}/bin/post-alert hardware ${hardwareConfig}";
            Type = "oneshot";
          };
        };

        "alert-succeeded@" = {
          description = "Rearm a failed-service alert after a successful run";
          serviceConfig = {
            ExecStart = "${postAlert}/bin/post-alert unit-succeeded \"%i\"";
            Type = "oneshot";
          };
        }
        // afterBoot;

        # Reading pending updates is local; fresh metadata arrives only through the refresh job.
        fwupd-refresh = {
          # A switch stops polkit for a moment, and a refresh that falls into it fails and marks the whole switch failed.
          after = [ "polkit.service" ];
          onSuccess = [ "alert-firmware.service" ];
          wants = [ "polkit.service" ];
        };
      };

      timers.alert-hardware = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitInactiveSec = "1min";
        };
      };

      tmpfiles.rules = [ "d /var/lib/alerts 0700 root root -" ];
    };
  };
}
