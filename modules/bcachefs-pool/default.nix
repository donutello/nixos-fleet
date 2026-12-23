{
  config,
  lib,
  ...
}:

let
  cfg = config.homelab.storage;
in
{
  imports = [ ../matrix-alerts ];

  options.homelab.storage.degradedFileSystems = lib.mkOption {
    default = [ "/" ];
    description = ''
      Bcachefs mount points that must remain read-write with a member missing. Each entry must also be declared in
      fileSystems so its devices and remaining mount options stay with the host.
    '';
    type = lib.types.listOf lib.types.str;
  };

  config = {
    # This mode still refuses a mount where any data has lost its last readable copy.
    fileSystems = lib.genAttrs cfg.degradedFileSystems (_: {
      options = [ "degraded=yes" ];
    });

    services.bcachefs.autoScrub = {
      enable = true;
      interval = "monthly";
    };
  };
}
