{
  config,
  lib,
  ...
}:

let
  cfg = config.homelab.storage;

  rootDevice =
    let
      firstDevice = lib.head (lib.splitString ":" config.fileSystems."/".device);
    in
    if lib.hasPrefix "LABEL=" firstDevice then
      "/dev/disk/by-label/" + lib.removePrefix "LABEL=" firstDevice
    else if lib.hasPrefix "UUID=" firstDevice then
      "/dev/disk/by-uuid/" + lib.removePrefix "UUID=" firstDevice
    else if lib.hasPrefix "PARTLABEL=" firstDevice then
      "/dev/disk/by-partlabel/" + lib.removePrefix "PARTLABEL=" firstDevice
    else if lib.hasPrefix "PARTUUID=" firstDevice then
      "/dev/disk/by-partuuid/" + lib.removePrefix "PARTUUID=" firstDevice
    else if lib.hasPrefix "ID=" firstDevice then
      "/dev/disk/by-id/" + lib.removePrefix "ID=" firstDevice
    else
      firstDevice;

  sealPath = "/run/bcachefs-tpm-unlock.cred";
  sealName = builtins.baseNameOf (toString cfg.rootSealFile);
  bcachefsPackage = config.boot.bcachefs.package;
  systemdPackage = config.boot.initrd.systemd.package;
in
{
  options.homelab.storage.rootSealFile = lib.mkOption {
    default = null;
    description = ''
      Optional systemd-creds seal containing the root filesystem's passphrase. Seal it with only the local TPM2 key,
      bound to PCR 7, and use the file's basename as its credential name. Null retains the native interactive unlock
      for a machine that has not been sealed yet.
    '';
    type = lib.types.nullOr lib.types.path;
  };

  config = {
    assertions = [
      {
        assertion = config.fileSystems."/".fsType == "bcachefs";
        message = "bcachefs-tpm-unlock requires a bcachefs root filesystem.";
      }
      {
        assertion = lib.all (swap: swap.randomEncryption.enable) config.swapDevices;
        message = "bcachefs-tpm-unlock requires every swap device to use random encryption.";
      }
      {
        # A resume image cannot survive the new random swap key, and a partial hibernation setup must not be hidden.
        assertion = config.boot.resumeDevice == "";
        message = "bcachefs-tpm-unlock cannot resume from randomly encrypted swap.";
      }
    ];

    boot.initrd = {
      secrets = lib.mkIf (cfg.rootSealFile != null) {
        # Interpolated, the seal is a store path of its own and travels with a system built on another machine; the bare
        # path only names the configuration's source, which doesn't.
        "${sealPath}" = "${cfg.rootSealFile}";
      };

      systemd = {
        services."unlock-bcachefs--" = lib.mkIf (cfg.rootSealFile != null) {
          after = [
            "initrd-nixos-copy-secrets.service"
            "tpm2.target"
          ];

          # Extending the native unit preserves its console prompt when the seal is absent, stale or unreadable.
          script = lib.mkForce ''
            if ${systemdPackage}/bin/systemd-creds decrypt --name=${lib.escapeShellArg sealName} ${sealPath} - |
              ${bcachefsPackage}/bin/bcachefs unlock ${lib.escapeShellArg rootDevice}
            then
              printf 'unlocked / using the TPM\n'
            else
              printf 'falling back to interactive unlocking...\n'
              ${systemdPackage}/bin/systemd-ask-password --timeout=0 "enter passphrase for /" | exec ${bcachefsPackage}/bin/bcachefs unlock ${lib.escapeShellArg rootDevice}
            fi
          '';

          wants = [
            "initrd-nixos-copy-secrets.service"
            "tpm2.target"
          ];
        };

        storePaths = lib.optional (cfg.rootSealFile != null) "${systemdPackage}/bin/systemd-creds";

        tpm2.enable = true;
      };
    };
  };
}
