{ pkgs, ... }:

{
  # Software installation, music playback and PDF reading are handled by other applications.
  environment.plasma6.excludePackages = with pkgs.kdePackages; [
    discover
    elisa
    okular
  ];

  services = {
    desktopManager.plasma6.enable = true;
    # Plasma prepares SDDM's session, theme and Wayland settings but enables no display manager itself.
    displayManager.sddm.enable = true;
  };
}
