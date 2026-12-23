{ modules, ... }:

{
  imports = [
    modules.minecraft-neoforge-and-drasl
    modules.nspawn-gpu-desktop
  ];

  homelab = {
    gpuDesktop = {
      address = "192.0.2.2";
      card = "desktop";
      cpuWeight = 200;
      host = "gpu-desktop";
      # The inner desktop reaches DNS at the host end of this private link.
      hostAddress = "192.0.2.1";
      memoryHigh = "8G";
      memoryMax = "12G";
    };

    home.unitSwitches = {
      desktop.unit = "container@gpu-desktop.service";
      minecraft.unit = "minecraft-server-forge.service";
    };

    minecraft = {
      gamePort = 25565;
      heap = "4G";
      memoryMax = "5G";
      motd = "Example survival server";
      pins = {
        # Drasl directs current servers to this maintained authlib-injector fork.
        javaAgent = {
          hash = "sha256-C/w4iPk5jkawloOABMsqlvjYdP5kZ3pUGpJfpzEVeho=";
          url = "https://github.com/unmojang/Loki/releases/download/v2.6.7/Loki-2.6.7.jar";
          # pinned: https://github.com/unmojang/Loki/releases
          version = "2.6.7";
        };
        minecraftVersion = "1.21.1";
        # A real mod pack is a fleet's own tested selection; the example needs only the complete pin structure.
        mods = {
          both = { };
          client = { };
          datapacks = { };
          server = { };
        };
        neoForge = {
          # pinned: https://maven.neoforged.net/releases/net/neoforged/neoforge/maven-metadata.xml
          version = "21.1.268";
        };
      };
    };
  };
}
