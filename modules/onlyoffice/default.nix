{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  hostName = config.networking.hostName;
  cloudHost = "cloud.${fleet.domain}";
  officeHost = "office.${fleet.domain}";
  nonceDirectory = "/run/onlyoffice-nginx";
  nonceFile = "${nonceDirectory}/security-nonce.conf";

  documentServerSettings = pkgs.writeText "onlyoffice-local.json" (
    builtins.toJSON {
      services.CoAuthoring = {
        aiSettings.allowBrowserProxy = false;
        autoAssembly.enable = true;
        ipfilter = {
          errorcode = 403;
          rules = [
            {
              address = cloudHost;
              allowed = true;
            }
            {
              address = "*";
              allowed = false;
            }
          ];
          useforrequest = false;
        };
        "request-filtering-agent" = {
          allowMetaIPAddress = false;
          # Nextcloud's name is loopback on this host.
          allowPrivateIPAddress = true;
        };
        statsd.useMetrics = false;
      };
    }
  );

  installDocumentServerSettings = pkgs.writeShellScript "install-onlyoffice-local-settings" ''
    ${pkgs.coreutils}/bin/install -m 0644 ${documentServerSettings} /run/onlyoffice/config/local.json
  '';

  # The cache-link nonce is disposable and independent of the Nextcloud signing key, so rotating either credential does not retain the other.
  renderOfficeNonce = pkgs.writeShellApplication {
    name = "render-office-nonce";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssl
    ];
    text = ''
      umask 027
      install -d -m 0750 -o root -g onlyoffice ${lib.escapeShellArg nonceDirectory}

      if [ ! -s ${lib.escapeShellArg nonceFile} ]; then
        nonce="$(openssl rand -hex 32)"
        temporary=${lib.escapeShellArg "${nonceFile}.tmp"}
        # The variable is nginx's, not the shell's.
        # shellcheck disable=SC2016
        printf 'set $secure_link_secret "%s";\n' "$nonce" > "$temporary"
        chown root:onlyoffice "$temporary"
        chmod 0440 "$temporary"
        mv -- "$temporary" ${lib.escapeShellArg nonceFile}
      fi
    '';
  };
in
{
  imports = [ ../nginx-edge ];

  config = {
    age.secrets.office-jwt = {
      file = secrets + "/${hostName}/office-jwt.age";
      group = "onlyoffice";
      mode = "0400";
      owner = "onlyoffice";
    };

    homelab.proxy.office = {
      clientMaxBodySize = "32G";
      port = config.services.onlyoffice.port;
    };

    services = {
      nginx.virtualHosts.${officeHost}.locations."/".proxyPass =
        # The packaged module always defines this location; the fleet proxy must win so its header and upload policies apply.
        lib.mkForce "http://127.0.0.1:${toString config.services.onlyoffice.port}";

      onlyoffice = {
        enable = true;
        allowLocalConnections = true;
        hostname = officeHost;
        jwtSecretFile = config.age.secrets.office-jwt.path;
        securityNonceFile = nonceFile;
      };
    };

    systemd.services = {
      nginx = {
        after = [ "office-secrets.service" ];
        requires = [ "office-secrets.service" ];
      };

      office-secrets = {
        before = [
          "nginx.service"
          "onlyoffice-docservice.service"
        ];
        description = "Render the document server's disposable cache-link credential";
        serviceConfig = {
          ExecStart = "${renderOfficeNonce}/bin/render-office-nonce";
          RemainAfterExit = true;
          Type = "oneshot";
        };
        wantedBy = [ "multi-user.target" ];
      };

      onlyoffice-converter = {
        # Both units share /run/onlyoffice; stopping the converter must not delete the configuration under the running docservice.
        serviceConfig.RuntimeDirectoryPreserve = "yes";
      };

      onlyoffice-docservice = {
        after = [ "office-secrets.service" ];
        requires = [ "office-secrets.service" ];
        serviceConfig.ExecStartPre =
          # The base renderer replaces the stock files on each start; local.json carries our policy without shadowing its JWT block.
          lib.mkAfter [ installDocumentServerSettings ];
      };
    };
  };
}
