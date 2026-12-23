{
  config,
  fleet,
  lib,
  secrets,
  ...
}:

let
  microbinPort = 8097;
in
{
  imports = [ ../nginx-edge ];

  age.secrets.share-auth.file = secrets + "/${config.networking.hostName}/share-auth.age";

  homelab.proxy = {
    share = {
      clientMaxBodySize = "2G";
      # Paste paths are bearer links, so neither private nor browser-encrypted paste paths may reach the access log.
      logRequestTarget = false;
      port = microbinPort;
    };
  };

  services = {
    microbin = {
      enable = true;
      passwordFile = config.age.secrets.share-auth.path;
      settings = {
        MICROBIN_BIND = "127.0.0.1";
        MICROBIN_DEFAULT_EXPIRY = "24hour";
        MICROBIN_DISABLE_TELEMETRY = true;
        MICROBIN_DISABLE_UPDATE_CHECKING = true;
        MICROBIN_ENABLE_BURN_AFTER = true;
        MICROBIN_ENCRYPTION_CLIENT_SIDE = true;
        MICROBIN_ENCRYPTION_SERVER_SIDE = true;
        MICROBIN_MAX_EXPIRY = "1week";
        MICROBIN_MAX_FILE_SIZE_ENCRYPTED_MB = 256;
        MICROBIN_MAX_FILE_SIZE_UNENCRYPTED_MB = 2048;
        MICROBIN_PORT = microbinPort;
        MICROBIN_PRIVATE = true;
        MICROBIN_PUBLIC_PATH = "https://share.${fleet.domain}";
        # Upload authentication is enforced only in read-only mode.
        MICROBIN_READONLY = true;
      };
    };
  };

  systemd.services = {
    microbin = {
      # MicroBin accepts its published admin password and permits every upload when read-only mode has no uploader password.
      preStart = ''
        if [ -z "''${MICROBIN_ADMIN_USERNAME:-}" ] ||
          [ -z "''${MICROBIN_ADMIN_PASSWORD:-}" ] ||
          [ "''${MICROBIN_ADMIN_PASSWORD:-}" = "m1cr0b1n" ]; then
          echo "share-auth must set the admin username and a non-default admin password" >&2
          exit 1
        fi

        if [ -z "''${MICROBIN_UPLOADER_PASSWORD//[[:space:]]/}" ]; then
          echo "share-auth must set a non-empty uploader password" >&2
          exit 1
        fi
      '';
      serviceConfig.Restart = "always";
    };
  };
}
