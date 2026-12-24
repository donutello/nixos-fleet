{ lib, pkgs, ... }:

{
  # The askpass setting names the dialog only through a string, so keep its package reachable on its own.
  environment.systemPackages = [ pkgs.zenity ];

  # COSMIC has no graphical SSH prompt; Zenity's password dialog accepts a pasted passphrase.
  programs.ssh.askPassword = lib.mkForce "${pkgs.writeShellScript "ssh-askpass" ''
    exec ${lib.getExe pkgs.zenity} --title "OpenSSH" --password --text "''${1-}"
  ''}";

  services = {
    desktopManager.cosmic.enable = true;
    displayManager.cosmic-greeter.enable = true;
    # The login screen's on-screen keyboard outlives it at every sign-in and then takes memory without end: 12 GB in two
    # minutes. What a person leaves running when they sign out isn't touched.
    logind.settings.Login = {
      KillOnlyUsers = "cosmic-greeter";
      KillUserProcesses = true;
    };
  };
}
