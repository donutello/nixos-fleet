{
  config,
  fleet,
  lib,
  modules,
  pkgs,
  secrets,
  ...
}:

let
  repository = fleet.configRepository or null;
  forge = builtins.match "ssh://([^@/]+@)?([^/:]+)(:[0-9]+)?/.*" (repository.url or "");
  forgeHost = builtins.elemAt forge 1;
  needsKey = forge != null;
in
{
  imports = [
    ./base.nix
    modules.agent-readonly-ssh
  ];

  config = lib.mkMerge [
    {
      # Non-administrative accounts should not be able to reach sudo's setuid attack surface.
      security.sudo.execWheelOnly = true;

      # Administration needs sessions, remote commands and file transfer; forwarding would make a server a network pivot.
      services.openssh.settings.DisableForwarding = true;
    }

    (lib.mkIf (repository != null) {
      # Nix runs git to fetch the repository, so without it an update by hand fails.
      environment.systemPackages = [ pkgs.git ];

      system.autoUpgrade = {
        enable = true;
        dates = "05:00";
        flake = "git+${repository.url}?ref=main";
        randomizedDelaySec = "30min";
      };
    })

    (lib.mkIf needsKey {
      age.secrets.config-read-key.file = secrets + "/${config.homelab.inventoryName}/config-read-key.age";

      programs.ssh = {
        # In the client's own configuration, so that an update by hand reads the repository the way the nightly one does.
        extraConfig = ''
          Match host ${forgeHost} localuser root
            IdentitiesOnly yes
            IdentityFile ${config.age.secrets.config-read-key.path}
        '';
        knownHosts.${forgeHost}.publicKey = repository.hostKey;
      };
    })
  ];
}
