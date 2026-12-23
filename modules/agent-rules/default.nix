{
  lib,
  modules,
  ...
}:

{
  imports = [ modules.devbox ];

  # Tool modules append their own rules; the common rules must remain ahead of them.
  config.homelab.devbox.rules = lib.mkBefore [
    ./general.md
    ./box.md
  ];
}
