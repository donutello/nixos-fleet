{
  fleet,
  inputs,
  lib,
  modules,
  pkgs,
  ...
}:

let
  routerRulesets = [
    "discord.srs"
    "google_ai.srs"
    "hodca.srs"
    "meta.srs"
    "russia_inside.srs"
    "telegram.srs"
  ];
in
{
  imports = [
    modules.desktop
    modules.gaming
    modules.home-router
    modules.laptop
    modules.workstation

    modules.cosmic-desktop
    modules.cups-and-airscan
    modules.limine-secure-boot
    modules.openwrt-deploy
    modules.plasma-desktop

    inputs.disko.nixosModules.disko
    inputs.nix-flatpak.nixosModules.nix-flatpak
  ];

  boot.loader = {
    efi.canTouchEfiVariables = true;
    limine.enable = true;
  };

  disko.devices = {
    bcachefs_filesystems.root = {
      mountpoint = "/";
      type = "bcachefs_filesystem";
      uuid = "00000000-0000-0000-0000-000000000002";
    };

    disk.main = {
      content = {
        partitions = {
          ESP = {
            content = {
              format = "vfat";
              mountpoint = "/boot";
              type = "filesystem";
            };
            name = "desktop-esp";
            size = "1G";
            type = "EF00";
          };

          root = {
            content = {
              filesystem = "root";
              label = "desktop-root";
              type = "bcachefs";
            };
            name = "desktop-root";
            size = "100%";
          };

          swap = {
            content = {
              randomEncryption = true;
              type = "swap";
            };
            name = "desktop-swap";
            size = "8G";
          };
        };
        type = "gpt";
      };
      device = "/dev/disk/by-id/nvme-Example_Desktop";
      type = "disk";
    };
  };

  homeRouter = {
    guestWifi = {
      encryption = "sae-mixed";
      key = "@guest-wifi-key@";
      radio = "radio0";
      ssid = "Example Guest";
    };

    luciPasswordHash = "@luci-password-hash@";

    mainWifi = {
      key = "@main-wifi-key@";
      ssid = "Example";
    };

    podkop = {
      authentication = "@podkop-authentication@";
      obfuscationPassword = "@podkop-obfuscation-password@";
      packageFiles = [
        (pkgs.writeText "luci-app-podkop.apk" "example")
        (pkgs.writeText "podkop.apk" "example")
      ];
      pinnedLists = map (name: {
        base64 = "c2FtcGxl";
        checksum = builtins.hashString "sha256" "sample";
        inherit name;
      }) routerRulesets;
      serverAddress = fleet.publicAddresses.server;
    };

    # The deploy sample discards this list, so the example uses a non-secret file instead of shipping a dummy secret.
    secretFiles = [ ../../fleet.nix ];
    site = "home";

    wan = {
      ipv6 = false;
      protocol = "dhcp";
    };

    wireguardEntrance = {
      addresses = [ "10.0.2.1/24" ];
      listenPort = 51820;
      peers = [
        {
          allowedIPs = [ "10.0.2.2/32" ];
          publicKey = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=";
        }
      ];
      privateKey = "@wireguard-entrance-private-key@";
    };
  };

  nixpkgs = {
    # The gaming and workstation predicates replace rather than compose, so the example keeps both package families allowed.
    config.allowUnfreePredicate = lib.mkForce (
      pkg: lib.hasPrefix "steam" (lib.getName pkg) || lib.getName pkg == "vscode"
    );

    hostPlatform = "x86_64-linux";
  };

  router = {
    deploy = {
      from = "desktop";
      hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINU8pRM0o7f26IriPjkHJqRGmNBSlsOmAEo4iqehrcjQ";
      identityFile = "/var/lib/router-deploy/id_ed25519";
    };
    image.profile = "example";
  };

  services = {
    flatpak = {
      enable = true;
      packages = [ "org.polymc.PolyMC" ];
      uninstallUnmanaged = true;
      # Flatpaks sit outside the store and its rollbacks, so their own timer keeps them patched.
      update.auto = {
        enable = true;
        onCalendar = "weekly";
      };
    };
  };

  system.stateVersion = "26.11";
}
