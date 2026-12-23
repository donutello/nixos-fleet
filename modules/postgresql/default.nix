{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.database;
  databaseNames = lib.sort lib.lessThan (lib.unique cfg.databases);
  personalPeople = lib.optionals cfg.externalAccess (lib.attrNames fleet.people);
  port = 5432;

  restrictedClauses = {
    bypassrls = false;
    createdb = false;
    createrole = false;
    login = true;
    replication = false;
    superuser = false;
  };

  serviceUsers = map (name: {
    ensureClauses = restrictedClauses;
    ensureDBOwnership = true;
    inherit name;
  }) databaseNames;

  personalUsers = map (name: {
    ensureClauses = restrictedClauses // {
      createdb = true;
    };
    inherit name;
  }) personalPeople;

  revokePublicConnections = lib.optionalString (databaseNames != [ ]) ''
    set -e
    ${lib.concatMapStrings (database: ''
      psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres \
        --command ${lib.escapeShellArg "REVOKE CONNECT ON DATABASE \"${database}\" FROM PUBLIC;"}
    '') databaseNames}
  '';

  externalName = "db.${fleet.domain}";
  certificateService = "database-certificate.service";
  baseCertificateService = "acme-${externalName}.service";
  certificateSource = config.security.acme.certs.${externalName}.directory;
  tlsDirectory = "/var/lib/database-tls";

  copyCertificate = pkgs.writeShellScript "database-certificate" ''
    set -eu

    ${pkgs.coreutils}/bin/install -d -m 0700 -o postgres -g postgres ${tlsDirectory}
    ${pkgs.coreutils}/bin/install -m 0600 -o postgres -g postgres \
      ${certificateSource}/fullchain.pem ${tlsDirectory}/fullchain.pem
    ${pkgs.coreutils}/bin/install -m 0600 -o postgres -g postgres \
      ${certificateSource}/key.pem ${tlsDirectory}/key.pem
  '';

  externalAuthentication = lib.concatMapStrings (person: ''
    hostssl all ${person} 0.0.0.0/0 scram-sha-256
    hostssl all ${person} ::/0 scram-sha-256
  '') personalPeople;

  personalSecrets = lib.listToAttrs (
    map (
      person:
      lib.nameValuePair "postgres-${person}" {
        file = secrets + "/${config.networking.hostName}/postgres-${person}.age";
        group = "postgres";
        mode = "0400";
        owner = "postgres";
      }
    ) personalPeople
  );

  personalPasswordSetup = ''
    set -e

    set_role_password() {
      role="$1"
      password=$(< "$2")
      if [ -z "$password" ]; then
        printf 'empty password for database role %s\n' "$role" >&2
        return 1
      fi
      escaped_password=$(printf '%s' "$password" | ${pkgs.gnused}/bin/sed "s/'/&&/g")

      # Standard input keeps passwords out of the store and process arguments; these session settings also keep them out of statement logs.
      printf "SET standard_conforming_strings = on;\nSET log_statement = 'none';\nSET log_min_error_statement = 'panic';\nALTER ROLE \"%s\" PASSWORD '%s';\n" \
        "$role" "$escaped_password" |
        psql --no-psqlrc --set ON_ERROR_STOP=1 --dbname postgres
    }

    ${lib.concatMapStrings (person: ''
      set_role_password ${lib.escapeShellArg person} ${
        lib.escapeShellArg config.age.secrets."postgres-${person}".path
      }
    '') personalPeople}
  '';
in
{
  options.homelab.database = {
    databases = lib.mkOption {
      default = [ ];
      description = ''
        Service databases managed on this server. Each entry creates a database and a same-named login role that owns it;
        the service authenticates as the same-named Unix user over the local peer-authenticated socket. Every entry also
        receives an on-demand postgresqlBackup-<name>.service dump under services.postgresqlBackup.location. Databases
        outside this registry, including those created through personal roles, are never selected for dumping.
      '';
      type = lib.types.listOf lib.types.str;
    };

    externalAccess = lib.mkOption {
      default = false;
      description = ''
        Whether this host accepts personal database logins over TLS at db.<fleet domain>. Every person in fleet.people
        receives a login role that may create databases but cannot connect to registered service databases. The host must
        also run nginx for certificate issuance. Passwords come from postgres-<person>.age in the host's secrets folder.
      '';
      type = lib.types.bool;
    };
  };

  config = lib.mkMerge [
    {
      services = {
        postgresql = {
          enable = true;
          ensureDatabases = databaseNames;
          ensureUsers = serviceUsers ++ personalUsers;

          # Nextcloud's supported range ends at 18, so every service stays on that major until Nextcloud moves.
          # pinned: https://www.postgresql.org/support/versioning/
          # Synapse refuses any other locale, and C keeps the indexes valid when glibc changes its sorting.
          initdbArgs = [
            "--encoding=UTF8"
            "--locale=C"
          ];
          package = pkgs.postgresql_18;
          settings = {
            password_encryption = "scram-sha-256";
            inherit port;
          };
        };

        # Only registered service databases get on-demand dump units; the backup sender supplies their ordering and timing.
        postgresqlBackup = {
          enable = databaseNames != [ ];
          backupAll = false;
          databases = databaseNames;
          startAt = [ ];
        };
      };

      # The upstream setup script is the oneshot's ExecStart, so additions belong there rather than in a nonexistent postStart.
      systemd.services.postgresql-setup.script = lib.mkAfter (
        revokePublicConnections + lib.optionalString cfg.externalAccess personalPasswordSetup
      );
    }

    (lib.mkIf cfg.externalAccess {
      age.secrets = personalSecrets;

      assertions = [
        {
          assertion = config.services.nginx.enable;
          message = "External database access requires nginx for certificate issuance";
        }
      ];

      networking.firewall.allowedTCPPorts = [ port ];

      security.acme.certs.${externalName} = {
        postRun = ''
          systemctl start ${certificateService}
        '';
        reloadServices = [ "postgresql.service" ];
      };

      services = {
        nginx.virtualHosts.${externalName} = {
          enableACME = true;
          forceSSL = true;
          locations."/".return = 404;
        };

        postgresql = {
          authentication = lib.mkBefore externalAuthentication;
          enableTCPIP = true;
          settings = {
            ssl = true;
            ssl_cert_file = "${tlsDirectory}/fullchain.pem";
            ssl_key_file = "${tlsDirectory}/key.pem";
          };
        };
      };

      systemd.services = {
        # The base ACME unit needs no network, and an inactive oneshot can run again before every renewal reload.
        database-certificate = {
          after = [ baseCertificateService ];
          description = "Copy the web certificate for database TLS";
          requires = [ baseCertificateService ];
          serviceConfig = {
            ExecStart = copyCertificate;
            Type = "oneshot";
          };
        };

        postgresql = {
          after = [ certificateService ];
          requires = [ certificateService ];
        };
      };
    })
  ];
}
