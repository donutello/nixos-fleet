{
  config,
  fleet,
  pkgs,
  ...
}:

let
  # A home without its work keys yet must still log in cleanly.
  loadLoginKeys = pkgs.writeShellScript "load-login-keys" ''
    status=0
    for key in "$1/.ssh/devbox_$2_ed25519" "$1/.ssh/git_$2_ed25519"; do
      if [ -f "$key" ]; then
        ${config.programs.ssh.package}/bin/ssh-add "$key" || status=$?
      fi
    done
    exit "$status"
  '';
in
{
  imports = [
    ./desktop.nix
    ../modules/agent-programs.nix
    ../modules/sessions-tunnel
  ];

  environment.systemPackages = with pkgs; [
    deckcraft
    element-desktop
    gridcraft
    kdePackages.krdc
    kdePackages.skanpage
    lightcraft
    nextcloud-client
    nixfmt
    pdfcraft
    photocraft
    # This client build avoids the proprietary Sciter runtime used by the other client build.
    rustdesk-flutter
    soundcraft
    t3code
    uv
    vectorcraft
    vscode
    wordcraft
  ];

  # Keep the editor's unfree licence exception from extending to every other package; a list merges with
  # the other profiles' exceptions where a predicate would clash.
  nixpkgs.config.allowUnfreePackages = [ "vscode" ];

  programs.atuin = {
    enable = true;
    settings = {
      sync_address = "https://atuin.${fleet.domain}";
      # Updates arrive with the system; the default check would still contact the hosted service hourly.
      update_check = false;
    };
  };

  systemd.user.services.load-login-keys = {
    after = [
      "graphical-session.target"
      "ssh-agent.service"
    ];
    # The loader has no terminal, so it must always use the desktop's passphrase prompt.
    environment = {
      SSH_ASKPASS = config.programs.ssh.askPassword;
      SSH_ASKPASS_REQUIRE = "force";
      SSH_AUTH_SOCK = "%t/ssh-agent";
    };
    partOf = [ "graphical-session.target" ];
    serviceConfig = {
      ExecStart = "${loadLoginKeys} %h %u";
      RemainAfterExit = true;
      Type = "oneshot";
    };
    wantedBy = [ "graphical-session.target" ];
    wants = [ "ssh-agent.service" ];
  };
}
