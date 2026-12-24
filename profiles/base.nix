{
  config,
  fleet,
  inputs,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  hostName = config.networking.hostName;
  hasIdentity = builtins.hasAttr hostName (fleet.hostIdentities or { });
  inventoryName = config.homelab.inventoryName;
  admins = (fleet.hostAdmins or { }).${inventoryName} or [ ];
  cache = fleet.cache or null;
  hasCache = cache != null;
  hasCacheLogin = hasCache && hasIdentity;
  timeServers = [
    "0.ru.pool.ntp.org"
    "1.ru.pool.ntp.org"
    "2.ru.pool.ntp.org"
    "3.ru.pool.ntp.org"
  ];
in
{
  imports = [ inputs.agenix.nixosModules.default ];

  options.homelab.inventoryName = lib.mkOption {
    default = config.networking.hostName;
    defaultText = lib.literalExpression "config.networking.hostName";
    description = "The machine's name in fleet.hostAdmins and under secrets/ when that differs from its network host name.";
    type = lib.types.str;
  };

  config = {
    age = {
      # Secret decryption uses only the installer-made identity, never an SSH host key as a silent fallback.
      identityPaths = [ "/etc/ssh/agenix_ed25519" ];
      secrets =
        lib.optionalAttrs hasCacheLogin {
          nix-cache-netrc.file = secrets + "/${inventoryName}/nix-cache-netrc.age";
        }
        // builtins.listToAttrs (
          map (
            name:
            lib.nameValuePair "password-${name}" {
              file = secrets + "/${inventoryName}/password-${name}.age";
            }
          ) admins
        );
    };

    boot.supportedFilesystems = [ "bcachefs" ];

    # PostgreSQL opens a database only while the locale it was created with is installed.
    i18n.defaultLocale = "en_GB.UTF-8";

    networking = {
      firewall = {
        checkReversePath = "loose";
        filterForward = false;
      };
      # For a router that stops answering.
      nameservers = [ "77.88.8.8" ];
      # NixOS ranks the fixed resolver above DHCP's; asked first, it would lead around the router's VPN.
      resolvconf.extraConfig = ''
        interface_order='lo lo[0-9]* *.dhcp'
      '';
      dhcpcd = {
        # When a renewal changes only the address's mask, the kernel drops the default route and dhcpcd doesn't put it back.
        runHook = ''
          if [ -n "''${new_routers:-}" ] && [ -n "''${old_subnet_mask:-}" ] && [ "$old_subnet_mask" != "$new_subnet_mask" ]; then
            ${pkgs.iproute2}/bin/ip route replace default via "''${new_routers%% *}" dev "$interface" \
              proto dhcp src "$new_ip_address" metric "$ifmetric"
          fi
        '';
        # An IPv6 link address arrives first and reaches nothing; downloads at boot started on it and failed.
        wait = "ipv4";
      };
      nftables.enable = true;
      inherit timeServers;
    };

    nix = {
      channel.enable = false;
      gc = {
        # The cache collector knows what must remain available; two collectors must never run on one machine.
        automatic = !config.services.harmonia.gc.automatic;
        dates = "weekly";
        options = "--delete-older-than 7d";
      };
      # Both lookup forms use the locked input already in the system closure, without a channel or network access.
      nixPath = [ "nixpkgs=${inputs.nixpkgs.outPath}" ];
      registry.nixpkgs.flake = inputs.nixpkgs;
      settings = {
        # A cache connection fails quickly, and a failed substitution must not turn into a long source build.
        connect-timeout = 5;
        experimental-features = [
          "flakes"
          "nix-command"
        ];
        fallback = false;
        # cache.nixos-cuda.org stops answering when many lookups share one HTTP/2 connection, and each then waits five minutes.
        http2 = false;
        # A host without an identity keeps any manually installed login at Nix's default netrc path.
        netrc-file = lib.mkIf hasCacheLogin config.age.secrets.nix-cache-netrc.path;
        require-sigs = true;
        substituters = lib.mkForce (
          lib.optional hasCache cache.url
          ++ [
            "https://cache.nixos.org/"
            "https://cache.nixos-cuda.org"
          ]
        );
        trusted-public-keys = lib.mkForce (
          lib.optional hasCache cache.publicKey
          ++ [
            "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
            "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
          ]
        );
      };
    };

    security.sudo.wheelNeedsPassword = true;

    # A download that stalls is given up and tried again; without this one frozen connection holds a build for ever.
    systemd.services.nix-daemon.environment.NIX_CURL_FLAGS = "--speed-limit 1024 --speed-time 60";

    services = {
      openssh = {
        enable = true;
        settings = {
          KbdInteractiveAuthentication = false;
          PasswordAuthentication = false;
          PermitRootLogin = "no";
        };
      };
      # If another profile enables resolved, DHCP remains primary and no compiled-in foreign resolvers are used.
      resolved.settings.Resolve = {
        DNS = [ ];
        FallbackDNS = [ "77.88.8.8" ];
      };
      # timesyncd otherwise consumes networking.timeServers only as its fallback.
      timesyncd.servers = timeServers;
    };

    time.timeZone = "Europe/Moscow";

    users = {
      # Administrator passwords are declared as secrets; a host without password secrets may manage its users locally.
      mutableUsers = lib.mkDefault false;
      users = lib.genAttrs admins (
        name:
        let
          user = fleet.people.${name};
        in
        {
          extraGroups = [ "wheel" ];
          hashedPasswordFile = config.age.secrets."password-${name}".path;
          isNormalUser = true;
          openssh.authorizedKeys.keys = [ user.fleetKey ];
        }
      );
    };
  };
}
