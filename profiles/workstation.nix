{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  repository = fleet.configRepository or null;
  forgeHost = builtins.elemAt (builtins.match "ssh://([^@/]+@)?([^/:]+)(:[0-9]+)?/.*" repository.url) 1;

  # Run as the person: the repository and the inputs beside it open with their own forge key, which root hasn't got.
  # Only the switch itself takes sudo. The host's name picks the configuration.
  updateSystem = pkgs.writeShellApplication {
    name = "update-system";
    runtimeInputs = [
      config.system.build.nixos-rebuild
      pkgs.git
    ];
    text = ''
      if [[ $EUID -eq 0 ]]; then
        echo "update-system: run it without sudo; it asks for the password itself" >&2
        exit 1
      fi
      exec nixos-rebuild switch --sudo --refresh --flake 'git+${repository.url}?ref=main' "$@"
    '';
  };

  # ssh tries no key called git_<person> on its own. Where the network lets no SSH out, the forge is reached through the
  # person's box, over the same way as its sessions.
  via = config.homelab.sessionsTunnel.via;
  forgeLogin = ''
    Host ${forgeHost}
      IdentityFile ~/.ssh/git_%u_ed25519
      IdentityFile ~/.ssh/id_ed25519
    ${lib.optionalString (via != null) ''
      # The box takes its own key or the person's fleet key, whichever this machine has.
        ProxyCommand ssh -i ~/.ssh/devbox_''${USER}_ed25519 -i ~/.ssh/fleet_''${USER}_ed25519 -p ${toString via.port} -o HostKeyAlias=box-''${USER} -o StrictHostKeyChecking=accept-new -W %h:%p ''${USER}@${via.host}
    ''}
    # Lines that other modules add after these are for every host again.
    Host *
  '';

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
    ../modules/desktop-models
    ../modules/sessions-tunnel
  ];

  environment.systemPackages =
    lib.optionals (repository != null) [
      pkgs.git
      updateSystem
    ]
    ++ (with pkgs; [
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
    ]);

  programs.ssh = lib.optionalAttrs (repository != null) {
    extraConfig = forgeLogin;
    knownHosts.${forgeHost}.publicKey = repository.hostKey;
  };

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
