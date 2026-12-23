{ inputs }:

[
  inputs.nix-minecraft.overlay

  (
    final: prev:
    let
      system = final.stdenv.hostPlatform.system;
      unstable = import inputs.nixpkgs-unstable {
        inherit (prev) config;
        inherit system;
      };
    in
    {
      hermes-agent = inputs.hermes-agent.packages.${system}.default;

      homelab =
        (final.lib.packagesFromDirectoryRecursive {
          inherit (final) callPackage;
          directory = ../pkgs;
        })
        // {
          agents = [
            # The channel's Claude Code build lacks fixes carried by unstable; one shared input keeps
            # workstations and devboxes on the same client.
            unstable.claude-code
            # The channel's Codex build lacks fixes carried by unstable; it moves with the other agent clients
            # so workstations and devboxes cannot drift apart.
            unstable.codex
            # The channel's opencode build lacks fixes carried by unstable; sharing the agents' input keeps its
            # behaviour consistent between workstations and devboxes.
            unstable.opencode
          ];
        };

      nextcloud35Packages = prev.nextcloud35Packages.overrideScope (
        _: super: {
          apps = super.apps // {
            # x2t crashes on some HTML and Markdown, and its thumbnails would shadow Nextcloud's own text previews.
            # After each connector update, request HTML and Markdown previews again; remove the override when
            # those requests no longer select OnlyOffice.
            onlyoffice = final.runCommand "onlyoffice" { } ''
              cp -r ${super.apps.onlyoffice} $out
              chmod -R u+w $out
              ${final.lib.getExe final.jq} 'map(if .name | IN("htm", "html", "md") then .convert -= ["jpg"] end)' \
                ${super.apps.onlyoffice}/assets/document-formats/onlyoffice-docs-formats.json \
                > $out/assets/document-formats/onlyoffice-docs-formats.json
            '';
          };
        }
      );
    }
  )
]
