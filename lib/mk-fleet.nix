{ baseInputs, baseRoot }:

{ inputs, root }:

let
  # A fleet replaces the base's nixpkgs input with its own, so the branch's release cannot be read back from that input.
  baseRelease = "26.11";
  baseBranch = "release-${baseRelease}";

  # A module that reads another machine of its fleet finds it in self's systems; when the base checks its
  # example fleet, self is the base, which has none of its own.
  fleetInputs =
    baseInputs
    // inputs
    // {
      self = inputs.self // {
        inherit nixosConfigurations;
      };
    };
  inherit (fleetInputs.nixpkgs) lib;

  fleetRelease = lib.trivial.release;
  fleetBranch = "release-${fleetRelease}";

  system = "x86_64-linux";

  byName =
    directory:
    lib.mapAttrs' (
      entry: _: lib.nameValuePair (lib.removeSuffix ".nix" entry) (directory + "/${entry}")
    ) (builtins.readDir directory);

  optionalByName = directory: if builtins.pathExists directory then byName directory else { };

  baseModules = byName (baseRoot + "/modules") // byName (baseRoot + "/profiles");
  fleetModules = optionalByName (root + "/modules");
  duplicateModules = lib.intersectLists (lib.attrNames baseModules) (lib.attrNames fleetModules);

  modules =
    if duplicateModules == [ ] then
      baseModules // fleetModules
    else
      throw "Fleet modules duplicate base modules or profiles: ${lib.concatStringsSep ", " duplicateModules}";

  fleetPackagesDirectory = root + "/pkgs";
  fleetPackagesPresent = builtins.pathExists fleetPackagesDirectory;
  duplicatePackages = lib.intersectLists (lib.attrNames (byName (baseRoot + "/pkgs"))) (
    lib.attrNames (optionalByName fleetPackagesDirectory)
  );

  fleetPackageOverlay =
    if duplicatePackages != [ ] then
      throw "Fleet packages duplicate base packages: ${lib.concatStringsSep ", " duplicatePackages}"
    else
      final: prev: {
        homelab =
          prev.homelab
          // final.lib.packagesFromDirectoryRecursive {
            inherit (final) callPackage;
            directory = fleetPackagesDirectory;
          };
      };

  fleetOverlaysPresent = builtins.pathExists (root + "/overlays");

  overlays =
    (import (baseRoot + "/overlays") { inputs = fleetInputs; })
    ++ lib.optionals fleetPackagesPresent [ fleetPackageOverlay ]
    ++ (if fleetOverlaysPresent then import (root + "/overlays") { inputs = fleetInputs; } else [ ]);

  pkgs = import fleetInputs.nixpkgs {
    inherit system;
    inherit overlays;
  };

  fleet = import (root + "/fleet.nix");
  secrets = root + "/secrets";
  hostDirectories = lib.filterAttrs (_: type: type == "directory") (
    builtins.readDir (root + "/hosts")
  );

  nixosConfigurations = lib.mapAttrs (
    name: _:
    lib.nixosSystem {
      modules = [
        (root + "/hosts/${name}")
        {
          networking.hostName = lib.mkDefault name;
          nixpkgs.overlays = overlays;
          system.configurationRevision = fleetInputs.self.rev or fleetInputs.self.dirtyRev or null;
        }
      ];
      specialArgs = {
        # Modules pass `overlays` into every container's own package set, which a fresh evaluation would otherwise
        # leave without the homelab packages.
        inherit
          fleet
          modules
          overlays
          secrets
          ;
        inputs = fleetInputs;
      };
    }
  ) hostDirectories;
in
if fleetRelease == baseRelease then
  {
    checks.${system} = import (baseRoot + "/checks.nix") {
      base = baseRoot;
      inherit fleet modules pkgs;
      fleetRoot = root;
      hosts = nixosConfigurations;
    };

    formatter.${system} = pkgs.nixfmt-tree;

    inherit nixosConfigurations;
  }
else
  throw ''
    nixos-fleet branch ${baseBranch} is for NixOS ${baseRelease}, but the fleet's nixpkgs is NixOS ${fleetRelease}.
    Follow nixos-fleet branch ${fleetBranch} for this nixpkgs, or move the fleet's nixpkgs to NixOS ${baseRelease}.
  ''
