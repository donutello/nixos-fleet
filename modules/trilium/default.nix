{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  people = fleet.notebooks.people;
  instanceName = person: "trilium-${person}";
  secretName = person: "kanidm-trilium-${person}";
  dataDirectory = person: "/var/lib/trilium-${person}";
  origin = person: "https://notes-${person}.${fleet.domain}";

  # Only the local proxy uses these ports, so one range avoids a second per-person fleet value.
  ports = lib.listToAttrs (
    lib.imap0 (index: person: {
      name = person;
      value = config.homelab.trilium.firstPort + index;
    }) people
  );

  configFile =
    person:
    pkgs.writeText "${instanceName person}-config.ini" ''
      [General]
      instanceName=Trilium (${person})
      noDesktopIcon=true
      noBackup=false
      noAuthentication=false

      [Network]
      host=127.0.0.1
      port=${toString ports.${person}}
      https=false
      trustedReverseProxy=loopback

      [MultiFactorAuthentication]
      oauthBaseUrl=${origin person}
      oauthClientId=trilium-${person}
      oauthIssuerBaseUrl=https://login.${fleet.domain}/oauth2/openid/trilium-${person}
      oauthIssuerName=Kanidm
      oauthScope=openid profile email groups
    '';

  startScript =
    person:
    pkgs.writeShellScript "start-${instanceName person}" ''
      set -euo pipefail

      TRILIUM_MULTIFACTORAUTHENTICATION_OAUTHCLIENTSECRET="$(< "$CREDENTIALS_DIRECTORY/kanidm-client-secret")"
      export TRILIUM_MULTIFACTORAUTHENTICATION_OAUTHCLIENTSECRET
      exec ${lib.getExe pkgs.trilium-server}
    '';
in
{
  imports = [ ../restic-backup ];

  options.homelab.trilium.firstPort = lib.mkOption {
    default = 8100;
    description = ''
      First loopback port in the contiguous range assigned to notebooks in `fleet.notebooks.people` order.
      Change it if the range overlaps another service on the notebook host.
    '';
    type = lib.types.port;
  };

  config = {
    # On a shared host the sign-in module's ownership takes precedence; systemd still reads the file as root.
    age.secrets = lib.listToAttrs (
      map (person: {
        name = secretName person;
        value = {
          file = secrets + "/shared/${secretName person}.age";
          group = lib.mkDefault "root";
          mode = "0400";
          owner = lib.mkDefault "root";
        };
      }) people
    );

    assertions = [
      {
        assertion = config.networking.hostName == fleet.notebooks.host;
        message = "trilium must run on the fleet's notebook host.";
      }
      {
        assertion = people == [ ] || config.homelab.trilium.firstPort + builtins.length people - 1 <= 65535;
        message = "homelab.trilium.firstPort leaves too few ports for the configured notebooks.";
      }
    ];

    homelab = {
      backup.folders = map dataDirectory people;
      proxy = lib.listToAttrs (
        map (person: {
          name = "notes-${person}";
          value = {
            clientMaxBodySize = "1g";
            port = ports.${person};
          };
        }) people
      );
    };

    # The stock module has one hard-coded user and unit; separate instances keep each person's scripting and data apart.
    systemd = {
      services = lib.listToAttrs (
        map (person: {
          name = instanceName person;
          value = {
            description = "Personal notebook for ${person}";
            environment.TRILIUM_DATA_DIR = dataDirectory person;
            serviceConfig = {
              ExecStart = startScript person;
              Group = instanceName person;
              # PID 1 reads the shared secret before dropping privileges, keeping it unreadable by notebook users.
              LoadCredential = [
                "kanidm-client-secret:${config.age.secrets."${secretName person}".path}"
              ];
              PrivateTmp = true;
              User = instanceName person;
            };
            wantedBy = [ "multi-user.target" ];
          };
        }) people
      );
      tmpfiles.rules = lib.concatMap (person: [
        "d ${dataDirectory person} 0750 ${instanceName person} ${instanceName person} - -"
        "L+ ${dataDirectory person}/config.ini - - - - ${configFile person}"
      ]) people;
    };

    users = {
      groups = lib.genAttrs (map instanceName people) (_: { });
      users = lib.listToAttrs (
        map (person: {
          name = instanceName person;
          value = {
            description = "Trilium notebook for ${person}";
            group = instanceName person;
            home = dataDirectory person;
            isSystemUser = true;
          };
        }) people
      );
    };
  };
}
