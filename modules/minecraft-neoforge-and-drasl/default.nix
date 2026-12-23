{
  config,
  fleet,
  inputs,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.minecraft;
  serverName = "forge";
  gameDirectory = "${config.services.minecraft-servers.dataDir}/${serverName}";
  draslStateDirectory = "/var/lib/drasl";
  draslPort = 25585;
  draslUrl = "https://drasl.${fleet.domain}";
  javaAgent = pkgs.fetchurl { inherit (cfg.pins.javaAgent) hash url; };
  jars = lib.mapAttrs (_: lib.mapAttrsToList (_: pkgs.fetchurl)) cfg.pins.mods;
  escapeVersion = lib.replaceStrings [ "." " " ] [ "_" "_" ];
  neoForgeAttribute = "neoforge-${escapeVersion cfg.pins.minecraftVersion}-${escapeVersion cfg.pins.neoForge.version}";
  # Minecraft 1.21.1 targets Java 21; the upstream package otherwise selects the newest available JDK.
  serverPackage = pkgs.minecraftServers.${neoForgeAttribute}.override {
    jre_headless = pkgs.jdk21.headless;
  };
in
{
  imports = [
    inputs.nix-minecraft.nixosModules.minecraft-servers
    ../restic-backup
  ];

  options.homelab.minecraft = {
    gamePort = lib.mkOption {
      type = lib.types.port;
      description = "Public TCP port on which the game server listens.";
    };
    heap = lib.mkOption {
      type = lib.types.strMatching "[1-9][0-9]*[MG]";
      description = "Initial and maximum Java heap size, for example 8G.";
    };
    memoryMax = lib.mkOption {
      type = lib.types.str;
      description = "Systemd memory ceiling for the game service, above its Java heap size.";
    };
    motd = lib.mkOption {
      type = lib.types.str;
      description = "Message shown under the server's name in the players' server list.";
    };
    pins = lib.mkOption {
      type = lib.types.attrs;
      description = ''
        Minecraft and NeoForge versions, the Java authentication agent, and the mod and datapack
        URLs and hashes. The attribute set follows the fleet's Minecraft pins file.
      '';
    };
  };

  config = {
    # Drasl's signing key and SQLite sidecars must share the account database's snapshot.
    homelab.backup.folders = [
      "${gameDirectory}/ops.json"
      "${gameDirectory}/world"
      draslStateDirectory
    ];

    homelab.proxy.drasl = {
      clientMaxBodySize = "1m";
      logRequestTarget = true;
      port = draslPort;
    };

    services.drasl = {
      enable = true;
      settings = {
        BaseURL = draslUrl;
        DefaultAdmins = fleet.admins;
        Domain = "drasl.${fleet.domain}";
        EnableVanillaDefaultSkins = false;
        ListenAddress = "127.0.0.1:${toString draslPort}";
        # Offline UUIDs preserve player identities when a world moves from an offline-mode server.
        PlayerUUIDGeneration = "offline";
        RegistrationUsernamePassword.CreateNewPlayer = {
          Allow = true;
          RequireInvite = true;
        };
        StateDirectory = draslStateDirectory;
      };
    };

    services.minecraft-servers = {
      enable = true;
      eula = true;
      servers.${serverName} = {
        enable = true;
        autoStart = false;
        # FML rewrites its configuration at boot, so the update-check switch must be a writable copy.
        files."config/fml.toml".value = {
          versionCheck = false;
        };
        jvmOpts =
          "-Xms${cfg.heap} -Xmx${cfg.heap} " + "-javaagent:${javaAgent}=${draslUrl}/authlib-injector";
        openFirewall = true;
        package = serverPackage;
        # An in-game stop exits and starts the server again; an explicit systemctl stop leaves it stopped.
        restart = "always";
        serverProperties = {
          difficulty = "hard";
          enforce-whitelist = false;
          gamemode = "survival";
          hide-online-players = true;
          inherit (cfg) motd;
          online-mode = true;
          server-port = cfg.gamePort;
          white-list = false;
        };
        symlinks = {
          mods = pkgs.linkFarmFromDrvs "neoforge-mods" (jars.both ++ jars.server);
        }
        // lib.listToAttrs (
          map (pack: lib.nameValuePair "world/datapacks/${pack.name}" pack) jars.datapacks
        );
      };
    };

    system.build.minecraft-client-mods = pkgs.linkFarmFromDrvs "minecraft-client-mods" (
      jars.both ++ jars.client
    );

    systemd.services."minecraft-server-${serverName}".serviceConfig = {
      MemoryMax = cfg.memoryMax;
      ProtectSystem = "strict";
      ReadWritePaths = [ gameDirectory ];
    };
  };
}
