{
  inputs,
  lib,
  modules,
  ...
}:

let
  # A reused partition can still carry a filesystem signature, which would prevent a fresh format during installation.
  wipe = ''wipefs --all --force "$device"'';
in
{
  imports = [
    inputs.disko.nixosModules.disko
  ]
  ++ (with modules; [
    bcachefs-pool
    gpu-drivers-and-unlock
    gpu-fan-curves
    gpu-job-lock
    model-files
  ]);

  boot = {
    initrd.availableKernelModules = [
      "ahci"
      "nvme"
      "xhci_pci"
      "usbhid"
      "uas"
      "sd_mod"
    ];
    kernelModules = [ "kvm-intel" ];
    loader.limine = {
      enable = true;
      efiInstallAsRemovable = true;
    };
  };

  disko.devices = {
    bcachefs_filesystems.root = {
      mountpoint = "/";
      type = "bcachefs_filesystem";
      uuid = "00000000-0000-0000-0000-000000000001";
    };

    disk.main = {
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            content = {
              format = "vfat";
              mountOptions = [ "umask=0077" ];
              mountpoint = "/boot";
              preCreateHook = wipe;
              type = "filesystem";
            };
            label = "ESP";
            size = "1G";
            type = "EF00";
          };
          root = {
            content = {
              filesystem = "root";
              label = "system";
              preCreateHook = wipe;
              type = "bcachefs";
            };
            label = "primary";
            size = "100%";
          };
          swap = {
            content = {
              preCreateHook = wipe;
              type = "swap";
            };
            label = "swap";
            size = "8G";
          };
        };
      };
      device = "/dev/disk/by-id/nvme-Example_System";
      type = "disk";
    };
  };

  # This disk carries data across installations, so the declared system-disk layout never formats it.
  fileSystems."/mnt/bulk" = {
    device = "/dev/disk/by-uuid/00000000-0000-0000-0000-000000000002";
    fsType = "bcachefs";
  };

  hardware.cpu.intel.updateMicrocode = true;

  homelab = {
    gpu.cards = {
      desktop = {
        driver = "i915";
        out = true;
        pciAddress = "0000:03:00.0";
        roles = [
          "desktop"
          "transcoding"
        ];
      };
      main-a = {
        deviceFiles = [ "/dev/nvidia0" ];
        driver = "nvidia";
        pciAddress = "0000:01:00.0";
        roles = [ "main" ];
      };
      main-b = {
        deviceFiles = [ "/dev/nvidia1" ];
        driver = "nvidia";
        pciAddress = "0000:02:00.0";
        roles = [ "main" ];
      };
    };

    modelFiles.artifacts.helper-embedding = {
      files = [ "embeddinggemma-2-Q8_0.gguf" ];
      repo = "ggml-org/embeddinggemma-2-GGUF";
      # pinned: https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/commits/main
      revision = "6ea3e3a309d12a4779cfda98b8c19800d2d5da71";
    };
  };

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
