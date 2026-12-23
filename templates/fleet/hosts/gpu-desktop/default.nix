{ modules, ... }:

{
  imports = [
    modules.desktop
    modules.gaming
  ];

  # The server runs this desktop as a container on its own graphics card (the server's homelab.gpuDesktop).
  boot.isNspawnContainer = true;

  # A container has no hardware report of its own: it runs on the server's platform.
  nixpkgs.hostPlatform = "x86_64-linux";

  # The server's end of the private link answers DNS.
  networking.nameservers = [ "192.0.2.1" ];

  system.stateVersion = "26.11";
}
