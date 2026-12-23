{ config, lib, ... }:

{
  security.pam.services = {
    cosmic-greeter = lib.mkIf config.services.desktopManager.cosmic.enable {
      fprintAuth = true;
    };
    login.fprintAuth = true;
    sudo.fprintAuth = true;
    sudo-i.fprintAuth = true;
  };

  services.fprintd = {
    enable = true;
    # Background PAM clients must not be able to leave authentication waiting on the fingerprint reader.
    enablePam = false;
  };
}
