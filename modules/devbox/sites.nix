{
  fleet,
  lib,
  pkgs,
  ...
}:

let
  sitePython = ./site.py;

  siteSkill = pkgs.runCommand "devbox-publish-site-skill" { } ''
    mkdir -p "$out/fonts"
    cp -r ${./skills/publish-site}/. "$out/"
    chmod -R u+w "$out"

    install -m 0644 \
      "${pkgs.geist-font}/share/fonts/truetype/Geist[wght].ttf" \
      "$out/fonts/Geist.ttf"
    install -m 0644 \
      ${pkgs.inter}/share/fonts/truetype/InterVariable.ttf \
      "$out/fonts/Inter.ttf"
    install -m 0644 \
      "${pkgs.jetbrains-mono}/share/fonts/truetype/JetBrainsMono[wght].ttf" \
      "$out/fonts/JetBrainsMono.ttf"
  '';

  containerModule =
    { devbox, ... }:
    let
      host = fleet.publicAddresses.${fleet.agentSites.host};
      port = toString fleet.agentSites.port;
      knownHosts = pkgs.writeText "devbox-sites-known-hosts" ''
        [${host}]:${port} ${fleet.agentSites.hostKey}
      '';
      siteConfig = pkgs.writeText "devbox-sites.json" (
        builtins.toJSON {
          inherit host knownHosts;
          key = "${devbox.home}/.local/state/site/id_ed25519";
          port = fleet.agentSites.port;
          inherit (devbox) user;
        }
      );
      site = pkgs.writeShellApplication {
        name = "site";
        runtimeInputs = [ pkgs.openssh ];
        text = ''
          exec ${pkgs.python3}/bin/python3 ${sitePython} --config /etc/devbox/sites.json "$@"
        '';
      };
    in
    {
      environment = {
        etc."devbox/sites.json".source = siteConfig;
        systemPackages = [ site ];
      };
    };
in
{
  config = {
    homelab.devbox.containerModules = [ containerModule ];

    # Agents copy one skill directory, so its locally served fonts must be installed beside the stylesheet.
    homelab.devbox.skills.publish-site = lib.mkForce siteSkill;
  };
}
