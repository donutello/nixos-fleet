# The inventory of the example fleet's secrets. The ciphertext is committed here as placeholders:
# made-up values encrypted to the example recipients, so every secret the configuration names exists
# and its header matches this list.
let
  fleet = import ../fleet.nix;

  adminKeys = map (person: fleet.people.${person}.fleetKey) fleet.admins;

  hostKeys = map (host: fleet.hostIdentities.${host}) (builtins.attrNames fleet.hostIdentities);

  readers = keys: {
    armor = true;
    publicKeys = keys;
  };
in
{
  "desktop/nix-cache-netrc.age" = readers ([ fleet.hostIdentities.desktop ] ++ adminKeys);
  "desktop/password-sam.age" = readers ([ fleet.hostIdentities.desktop ] ++ adminKeys);
  "desktop/restic-password.age" = readers ([ fleet.hostIdentities.desktop ] ++ adminKeys);
  # Not installed yet: its identity joins fleet.hostIdentities, and this list, at its installation.
  "gpu-desktop/password-alex.age" = readers adminKeys;
  "server/agent-notice-alex.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/agent-notice-sam.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/call-api.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/call-registration.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/cdn-path.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/cdn-user.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/certificate-dns.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/cloud-smtp.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/config-read-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/config-write-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/devbox-browser-alex.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/devbox-browser-sam.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/forge-approval-alex.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/forge-approval-sam.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/github-approval-alex.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/github-approval-sam.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/guest-wifi-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/hysteria-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/hysteria-obfs.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/hysteria-user.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/llm-upkeep.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/llm-chat.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/login-admin.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/login-idm-admin.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/mail-admin.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/mail-dkim-ed25519.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/mail-dkim-rsa.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/matrix-authentication-encryption.age" = readers (
    [ fleet.hostIdentities.server ] ++ adminKeys
  );
  "server/matrix-authentication-signing.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/nix-cache-auth.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/nix-cache-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/nix-cache-netrc.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/office-jwt.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/open-subtitles.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/password-alex.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/postgres-alex.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/postgres-sam.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/project-ci-forgejo-alex.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/project-ci-forgejo-sam.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/remote-desktop-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/restic-htpasswd.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/restic-password.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/restic-rest.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/share-auth.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/site-cookie-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/site-dex-client.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/site-forgejo-client-secret.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/site-forgejo-token.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/site-github-client-secret.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/site-github-token.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/torrent-session.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/transcribe-hf.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/upkeep-forge.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/upkeep-github.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/upkeep-matrix.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/vault-admin.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/vikunja-session.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/vikunja-smtp.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/vpn-cdn.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/vpn-upstream.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/vpn-usage-ssh.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/warp-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "server/wireguard-key.age" = readers ([ fleet.hostIdentities.server ] ++ adminKeys);
  "shared/alert-bot.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-devbox-sites-login-provisioner.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-devbox-sites-login.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-forgejo.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-immich.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-jellyfin.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-matrix-authentication-service.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-nextcloud.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-open-webui.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-paperless.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-torrent.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-trilium-alex.age" = readers (hostKeys ++ adminKeys);
  "shared/kanidm-vikunja.age" = readers (hostKeys ++ adminKeys);
  "shared/llm-alex.age" = readers (hostKeys ++ adminKeys);
  "shared/llm-sam.age" = readers (hostKeys ++ adminKeys);
  "shared/matrix-authentication-synapse.age" = readers (hostKeys ++ adminKeys);
}
