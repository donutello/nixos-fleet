# The models opencode offers on a person's own machine: the ones their box has. On for the machines fleet.nix names in
# `desktopModels.hosts`, each of which has one person and can open that person's gateway token.
{
  config,
  fleet,
  lib,
  secrets,
  ...
}:

let
  inherit (config.homelab) inventoryName;

  desktop = fleet.desktopModels or null;
  enabled = desktop != null && lib.elem inventoryName desktop.hosts;
  people = fleet.hostAdmins.${inventoryName} or [ ];
  person = lib.head people;

  remote = if enabled then desktop.remote or { } else { };
  keyName = name: "remote-model-${name}-key";

  ownedSecret = file: {
    inherit file;
    owner = person;
    mode = "0400";
  };
in
{
  imports = [
    ../agent-programs.nix
    ../sessions-tunnel
  ];

  config = lib.mkIf enabled {
    assertions = [
      {
        assertion = lib.length people == 1;
        message = "desktopModels: ${inventoryName} needs exactly one person in hostAdmins, whose token it takes.";
      }
    ];

    age.secrets = {
      "llm-${person}" = ownedSecret (secrets + "/shared/llm-${person}.age");
    }
    // lib.mapAttrs' (
      name: model: lib.nameValuePair (keyName name) (ownedSecret (secrets + "/${model.keySecret}.age"))
    ) remote;

    homelab = {
      opencodeSettings = {
        model = "fleet/${fleet.inference.main.model}";
        providers = import ../../lib/opencode-providers.nix {
          inherit lib;
          mainModel = fleet.inference.main;
          remoteModels = lib.mapAttrs (
            name: model: model // { keyFile = config.age.secrets.${keyName name}.path; }
          ) remote;
          tokenFile = config.age.secrets."llm-${person}".path;
        };
      };

      # The box has each of these on its own loopback; its session tunnel brings them here.
      sessionsTunnel.forwards = lib.mapAttrs' (
        _: model: lib.nameValuePair (toString model.port) model.boxPort
      ) remote;
    };
  };
}
