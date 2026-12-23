{
  description = "A fleet built on nixos-fleet";

  # Move both release branches together when upgrading this fleet to a new NixOS release.
  inputs = {
    nixos-fleet = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "github:donutello/nixos-fleet/release-26.11";
    };

    nixpkgs.url = "github:nixos/nixpkgs?ref=nixos-26.11";
  };

  outputs =
    inputs@{ nixos-fleet, ... }:
    nixos-fleet.lib.mkFleet {
      inherit inputs;
      root = ./.;
    };
}
