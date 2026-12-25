{ lib, pkgs, ... }:

let
  # Bound to a key in COSMIC's settings.
  clipboardHistory = pkgs.writeShellScriptBin "clipboard-history" ''
    ${lib.getExe pkgs.cliphist} list | ${lib.getExe pkgs.fuzzel} --dmenu | ${lib.getExe pkgs.cliphist} decode | ${pkgs.wl-clipboard}/bin/wl-copy
  '';
in
{
  # The askpass setting names the dialog only through a string, so keep its package reachable on its own.
  environment.systemPackages = [
    clipboardHistory
    pkgs.zenity
  ];
  environment.sessionVariables.COSMIC_DATA_CONTROL_ENABLED = "1";

  # COSMIC has no clipboard history of its own.
  systemd.user.services.clipboard-history = {
    description = "Remember what is copied";
    partOf = [ "graphical-session.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.wl-clipboard}/bin/wl-paste --watch ${lib.getExe pkgs.cliphist} store";
      Restart = "on-failure";
    };
    wantedBy = [ "graphical-session.target" ];
  };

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
