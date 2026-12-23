{ pkgs, ... }:

{
  boot.loader.limine.secureBoot = {
    enable = true;
    autoEnrollKeys = {
      enable = true;
      # Some laptop firmware (ThinkPad T14s Gen 2a) has no default key list, so the default
      # firmware-builtin enrolment fails whole. Plug-in graphics cards start with option ROMs signed by
      # Microsoft's UEFI CA and show no picture at boot without it.
      extraArgs = [ "--microsoft" ];
    };
    autoGenerateKeys = true;
  };

  environment.systemPackages = [ pkgs.sbctl ];
}
