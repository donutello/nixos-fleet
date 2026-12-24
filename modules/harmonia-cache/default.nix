{
  config,
  fleet,
  inputs,
  lib,
  secrets,
  ...
}:

let
  # An input's own inputs are needed to evaluate it, and nothing that is built refers to them.
  inputSources = map (item: item.source) (
    builtins.genericClosure {
      startSet = map inputItem (lib.attrValues inputs);
      operator = item: map inputItem (lib.attrValues (item.input.inputs or { }));
    }
  );
  inputItem = input: {
    inherit input;
    key = builtins.unsafeDiscardStringContext input.outPath;
    source = input.outPath;
  };
in
{
  imports = [ ../nginx-edge ];

  config = {
    age.secrets = {
      nix-cache-auth = {
        file = secrets + "/${config.networking.hostName}/nix-cache-auth.age";
        group = config.services.nginx.group;
        mode = "0640";
        owner = "root";
      };
      nix-cache-key.file = secrets + "/${config.networking.hostName}/nix-cache-key.age";
    };

    homelab.proxy.cache = {
      clientMaxBodySize = "1m";
      logRequestTarget = true;
      extraConfig = ''
        auth_basic "fleet cache";
        auth_basic_user_file ${config.age.secrets.nix-cache-auth.path};
        limit_req zone=cache burst=20000 nodelay;
        limit_req_status 429;
      '';
      port = 5000;
    };

    # Runtime roots alone lose build-time-only tools and sources; retain derivation chains and their outputs for offline rebuilds.
    nix.settings = {
      keep-derivations = true;
      keep-outputs = true;
    };

    services = {
      harmonia = {
        cache = {
          enable = true;
          settings = {
            bind = "127.0.0.1:5000";
            # The lower number makes clients prefer this cache while leaving the public caches as fallbacks.
            priority = 30;
          };
          signKeyPaths = [ config.age.secrets.nix-cache-key.path ];
        };

        gc = {
          enable = true;
          automatic = true;
          dates = "weekly";
          # Profile generations can age out independently of the last system built for each machine.
          deleteOlderThan = "7d";
          gcRootsDirs = [ "/var/lib/config-builds/systems" ];
        };
      };

      nginx = {
        # Nix asks for every part of a system at once, several thousand for a desktop, and machines behind one router
        # share an address. The burst holds a few such systems and still ends a flood.
        commonHttpConfig = ''
          limit_req_zone $binary_remote_addr zone=cache:10m rate=100r/s;
        '';

        # Publish only the substituter surface; informational endpoints and arbitrary store-file browsing disclose more than clients need.
        virtualHosts.${fleet.cache.name}.locations = {
          "= /".return = 404;
          "= /metrics".return = 404;
          "= /version".return = 404;
          "^~ /serve/".return = 404;
        };
      };
    };

    # Flake sources are read while evaluating, so no build refers to them and only this keeps them.
    system.extraDependencies = inputSources;
  };
}
