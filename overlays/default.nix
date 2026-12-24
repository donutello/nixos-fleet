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

      # A newer model needs a newer client than even unstable has, so the newest release can be taken ahead of it, when
      # a fleet's admin asks. Unstable takes over by itself once it is as new (the exception to ADR-0010). To take the
      # newest release:
      #   base=https://downloads.claude.ai/claude-code-releases
      #   curl -fsSL "$base/$(curl -fsSL $base/latest)/manifest.zst.json" -o overlays/claude-code-manifest.json
      # pinned: https://downloads.claude.ai/claude-code-releases/latest
      claudeCodeNewest = final.lib.importJSON ./claude-code-manifest.json;
      claudeCode =
        if final.lib.versionOlder unstable.claude-code.version claudeCodeNewest.version then
          unstable.claude-code.override { manifest = claudeCodeNewest; }
        else
          unstable.claude-code;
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
            # The channel's Claude Code build lacks fixes carried by unstable; one shared package keeps
            # workstations and devboxes on the same client.
            claudeCode
            # The channel's Codex build lacks fixes carried by unstable; it moves with the other agent clients
            # so workstations and devboxes cannot drift apart.
            unstable.codex
            # The channel's opencode build lacks fixes carried by unstable; sharing the agents' input keeps its
            # behaviour consistent between workstations and devboxes.
            unstable.opencode
          ];
        };

      # From 12.11.3 on, a server with several disks shows an empty screen for more than three minutes before the menu.
      # Remove this when a newer version shows it at once.
      limine = prev.limine.overrideAttrs (
        finalAttrs: _: {
          version = "12.5.2";
          src = final.fetchurl {
            url = "https://github.com/Limine-Bootloader/Limine/releases/download/v${finalAttrs.version}/limine-${finalAttrs.version}.tar.gz";
            hash = "sha256-F4B4EzbWkMVR/FMFYEtMPj10mfbOvFBL+gzaO3EiE8E=";
          };
        }
      );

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
