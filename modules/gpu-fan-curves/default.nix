{
  config,
  lib,
  pkgs,
  ...
}:

let
  cards = config.homelab.gpu.cards;
  configuredHelper = lib.filterAttrs (
    _: card: card.driver == "nvidia" && lib.elem "helper" card.roles
  ) cards;
  configuredMain = lib.filterAttrs (
    _: card: card.driver == "nvidia" && lib.elem "main" card.roles
  ) cards;
  activeHelperEntries = lib.mapAttrsToList (name: card: { inherit name card; }) (
    lib.filterAttrs (_: card: !card.out) configuredHelper
  );
  mainEntries = lib.sort (a: b: a.card.pciAddress < b.card.pciAddress) (
    lib.mapAttrsToList (name: card: { inherit name card; }) configuredMain
  );
  indexedMain = lib.imap0 (channel: entry: entry // { inherit channel; }) mainEntries;
  activeMainEntries = lib.filter (entry: !entry.card.out) indexedMain;

  # tuned: the CMP 90HX reports its 93 °C core limit but no memory limit; its memory limit is 95 °C.
  helperCoreLimit = 93;
  helperMemoryLimit = 95;

  controllerCard =
    {
      channel,
      entry,
      helper ? false,
    }:
    {
      inherit channel;
      inherit (entry) name;
      inherit (entry.card) out pciAddress;
      coreLimit =
        if entry.card.coreLimit != null then
          entry.card.coreLimit
        else if helper then
          helperCoreLimit
        else
          null;
      memoryLimit =
        if entry.card.memoryLimit != null then
          entry.card.memoryLimit
        else if helper then
          helperMemoryLimit
        else
          null;
    };

  boardConfig = pkgs.writeText "gpu-fans-board.json" (
    builtins.toJSON {
      cards = map (
        entry:
        controllerCard {
          inherit entry;
          channel = 0;
          helper = true;
        }
      ) activeHelperEntries;
    }
  );
  unoConfig = pkgs.writeText "gpu-fans-uno.json" (
    builtins.toJSON {
      cards = map (
        entry:
        controllerCard {
          inherit entry;
          inherit (entry) channel;
        }
      ) indexedMain;
    }
  );

  controller = pkgs.writeShellApplication {
    name = "gpu-fans-controller";
    runtimeInputs = [
      config.hardware.nvidia.package.bin
      pkgs.homelab.gpu-temps
      pkgs.python3
    ];
    text = ''
      exec python3 ${./controller.py} "$@"
    '';
  };

  unoFirmware = pkgs.pkgsCross.avr.stdenv.mkDerivation {
    name = "gpu-fans-uno.hex";
    src = ./uno.ino;
    dontUnpack = true;
    buildPhase = ''
      $CXX -x c++ -std=gnu++17 -mmcu=atmega328p -DF_CPU=16000000UL \
        -Os -Wall -Wextra -ffunction-sections -fdata-sections \
        -fno-exceptions -fno-rtti -Wl,--gc-sections \
        -o uno.elf "$src"
      $OBJCOPY -O ihex -R .eeprom uno.elf "$out"
    '';
    dontInstall = true;
  };

  flashCommand = pkgs.writeShellApplication {
    name = "gpu-fans-uno-flash";
    runtimeInputs = [
      pkgs.avrdude
      pkgs.systemd
    ];
    text = ''
      systemctl stop gpu-fans-uno
      trap 'systemctl start --no-block gpu-fans-uno' EXIT
      avrdude -p m328p -c arduino -P "''${1:-/dev/gpu-fans}" -b 115200 \
        -U flash:w:${unoFirmware}:i
    '';
  };

  helperAlerts = lib.mapAttrs (_: _: {
    fan = {
      channel = 1;
      kind = "hwmon";
    };
    # The GPU module otherwise forwards null, which would leave the register-read memory sensor without an alert limit.
    memoryLimit = lib.mkForce helperMemoryLimit;
  }) configuredHelper;
  mainAlerts = lib.listToAttrs (
    map (entry: {
      inherit (entry) name;
      value.fan = {
        inherit (entry) channel;
        kind = "uno";
      };
    }) indexedMain
  );
in
{
  imports = [ ../gpu-drivers-and-unlock ];

  config = {
    assertions = [
      {
        assertion = lib.length (lib.attrValues configuredHelper) <= 1;
        message = "gpu-fans: the board controller supports one helper-card fan.";
      }
      {
        assertion = configuredMain == { } || lib.length mainEntries == 2;
        message = "gpu-fans: the Uno controller requires exactly two configured main cards.";
      }
    ];

    boot.kernelModules = lib.optional (configuredHelper != { }) "nct6775";

    environment.systemPackages = lib.optional (activeMainEntries != [ ]) flashCommand;

    homelab.alerts.cards = helperAlerts // mainAlerts;

    # The clone's CH340 bridge is the server's only USB serial device; device activation also covers a later reconnect.
    services.udev.extraRules = lib.mkIf (activeMainEntries != [ ]) ''
      SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", ATTRS{idProduct}=="7523", SYMLINK+="gpu-fans", TAG+="systemd", ENV{SYSTEMD_WANTS}+="gpu-fans-uno.service"
    '';

    systemd.services = {
      gpu-fans = lib.mkIf (activeHelperEntries != [ ]) {
        after = [ "systemd-modules-load.service" ];
        description = "Board fan following the helper card's temperatures";
        serviceConfig = {
          ExecStart = "${controller}/bin/gpu-fans-controller board ${boardConfig} --status /run/gpu-fans/status";
          # Restoring the header's original mode prevents a stopped controller from leaving manual fan control behind.
          ExecStopPost = pkgs.writeShellScript "gpu-fans-restore" ''
            cd /sys/devices/platform/nct6775.*/hwmon/hwmon* || exit 0
            for f in pwm1_mode pwm1_enable; do
              if [ -f "/run/gpu-fans/$f" ]; then
                cat "/run/gpu-fans/$f" > "$f"
              fi
            done
          '';
          Restart = "always";
          RestartSec = 5;
          RuntimeDirectory = "gpu-fans";
          RuntimeDirectoryPreserve = true;
        };
        wantedBy = [ "multi-user.target" ];
      };

      gpu-fans-uno = lib.mkIf (activeMainEntries != [ ]) {
        after = [ "dev-gpu\\x2dfans.device" ];
        bindsTo = [ "dev-gpu\\x2dfans.device" ];
        description = "Uno fans following the main cards' temperatures";
        serviceConfig = {
          ExecStart = "${controller}/bin/gpu-fans-controller uno ${unoConfig} --device /dev/gpu-fans --status /run/gpu-fans-uno/status";
          Restart = "always";
          RestartSec = 5;
          RuntimeDirectory = "gpu-fans-uno";
        };
        wantedBy = [ "multi-user.target" ];
      };
    };
  };
}
