{
  description = "Modules, packages and checks for fleets of NixOS machines";

  inputs = {
    # Secret recipients come from the fleet's Nix values instead of a second static key list.
    # Drop agenix if secrets stop being age files.
    agenix = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:ryantm/agenix";
    };

    # A mining card stays at full clocks when idle unless something lowers them.
    # Drop it when nixpkgs has the daemon, or no such card is left.
    nvidia-pstated = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:sasha0552/nvidia-pstated";
    };

    # Declarative layouts make installation repeatable without including disks whose data must survive it.
    # Drop disko if installs stop declaring their disk layouts in Nix.
    disko = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:nix-community/disko";
    };

    # The chat watch and upkeep use stable releases without following prereleases.
    # Drop the input if those jobs move off upstream's agent flake.
    hermes-agent = {
      inputs.home-manager.follows = "";
      # It keeps its own nixpkgs: it patches that one's tools, and its releases are only tested with it.
      # pinned: https://github.com/NousResearch/hermes-agent/releases
      url = "github:NousResearch/hermes-agent/v0.23.6";
    };

    # Flatpak is only for desktop applications the configuration names but does not package itself.
    # Drop it when no host names such an application.
    nix-flatpak.url = "github:gmodena/nix-flatpak/?ref=latest";

    # The game flake builds the modded server and client pack around one pin list.
    # Drop it if the game no longer uses that packaging.
    nix-minecraft = {
      inputs.flake-compat.follows = "";
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:Infinidoge/nix-minecraft";
    };

    # A fleet replaces this pin through follows; the base uses it for its own example-fleet checks and outputs.
    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-26.11";

    # The channel's mail module cannot run a supported server; use only this master-based PR's module, not its packages.
    # Drop the input when NixOS/nixpkgs#552103 reaches the release channel.
    nixpkgs-mail = {
      # pinned: https://github.com/NixOS/nixpkgs/pull/552103
      url = "github:NixOS/nixpkgs?rev=08a36c119ac8efd245bcca35d6955d83b5cabf3c";
    };

    # Agent clients need versions and fixes the release channel does not carry; each package line names its own reason.
    # Drop the input when every package can come from the release channel.
    nixpkgs-unstable.url = "github:nixos/nixpkgs?ref=nixos-unstable";

    # Applying router settings over SSH needs a watchdog that undoes a change which cuts the router off.
    # Move to github:donutello/nuci once the five deploy fixes are pushed there; drop the input if no router uses it.
    nuci = {
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.openwrt-imagebuilder.follows = "openwrt-imagebuilder";
      url = "github:lonerOrz/openwrt-nix";
    };

    # Building firmware separately from settings lets a clean flash prove that the settings are complete.
    # Drop the builder if the fleet stops building OpenWrt firmware.
    openwrt-imagebuilder = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:astro/nix-openwrt-imagebuilder";
    };
  };

  outputs =
    inputs@{ nixpkgs, ... }:
    let
      inherit (nixpkgs) lib;

      system = "x86_64-linux";

      byName =
        directory:
        lib.mapAttrs' (
          entry: _: lib.nameValuePair (lib.removeSuffix ".nix" entry) (directory + "/${entry}")
        ) (builtins.readDir directory);

      moduleFiles = byName ./modules;
      profileFiles = byName ./profiles;
      overlayList = import ./overlays { inherit inputs; };

      pkgs = import nixpkgs {
        # The flake's own checks evaluate every exported package, including those under CUDA's EULA and the agent
        # skill set; the example fleet's hosts allow unfree the same way.
        config.allowUnfree = true;
        inherit system;
        overlays = overlayList;
      };

      mkFleet = import ./lib/mk-fleet.nix {
        baseInputs = inputs;
        baseRoot = ./.;
      };

      exampleFleet = mkFleet {
        inherit inputs;
        root = ./templates/fleet;
      };
    in
    {
      checks.${system} = exampleFleet.checks.${system};

      formatter.${system} = pkgs.nixfmt-tree;

      lib.mkFleet = mkFleet;

      nixosModules = moduleFiles;

      nixosProfiles = profileFiles;

      overlays.default = lib.composeManyExtensions overlayList;

      # The agent client list selects packages for hosts; it is not itself an installable package. The two installers'
      # tools are here so that a fleet's runbook runs the locked ones.
      packages.${system} = builtins.removeAttrs pkgs.homelab [ "agents" ] // {
        inherit (inputs.agenix.packages.${system}) agenix;
        inherit (inputs.disko.packages.${system}) disko;
      };

      templates.default = {
        description = "A fleet built on nixos-fleet";
        path = ./templates/fleet;
      };
    };
}
