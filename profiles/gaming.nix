{
  config,
  lib,
  pkgs,
  ...
}:

let
  physicalMachine = !config.boot.isContainer;
  hardwareReport = config.hardware.facter.report;
  processorFeatures = lib.concatMap (processor: processor.features or [ ]) (
    hardwareReport.hardware.cpu or [ ]
  );
  detectsSplitLocks = lib.any (feature: lib.elem feature processorFeatures) [
    "bus_lock_detect"
    "split_lock_detect"
  ];
in
{
  boot = lib.mkIf physicalMachine {
    # Remove only the delay and serialization, retaining the kernel's warning about the application.
    # A reportless machine is safe to include: the sysctl exists without processor support and is then inert.
    kernel.sysctl."kernel.split_lock_mitigate" = lib.mkIf (
      hardwareReport == { } || detectsSplitLocks
    ) 0;

    kernelModules = [ "ntsync" ];
  };

  environment.systemPackages = with pkgs; [
    mangohud
    ryubing
  ];

  # Native games and 32-bit Proton games must both find MangoHud's Vulkan layers; installing its command
  # alone does not put those layers on the graphics driver's lookup paths.
  hardware.graphics = {
    extraPackages = [ pkgs.mangohud ];
    extraPackages32 = [ pkgs.mangohud ];
  };

  # Only Steam's redistributable package family needs an unfree exception here; Proton-GE is free software.
  nixpkgs.config.allowUnfreePredicate = pkg: lib.hasPrefix "steam" (lib.getName pkg);

  programs = {
    gamemode.enable = true;

    steam = {
      enable = true;
      extraCompatPackages = [ pkgs.proton-ge-bin ];
      # Pressure-vessel does not search the desktop's package data, so Steam needs the layer in its runtime too.
      extraPackages = [ pkgs.mangohud ];
      gamescopeSession.enable = true;
      localNetworkGameTransfers.openFirewall = false;
      protontricks.enable = true;
      remotePlay.openFirewall = false;
    };
  };
}
