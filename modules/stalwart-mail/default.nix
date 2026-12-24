{
  config,
  fleet,
  inputs,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  dataDir = "/var/lib/stalwart";
  stagedStore = "/var/backup/stalwart";

  prepareStore = pkgs.writeShellApplication {
    name = "prepare-mail-store";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      store=${lib.escapeShellArg dataDir}
      copy=${lib.escapeShellArg stagedStore}

      restart_store() {
        systemctl start stalwart.service
      }

      trap restart_store EXIT
      systemctl stop stalwart.service
      rm -rf -- "$copy"
      mkdir -p -- "$(dirname "$copy")"
      cp -a -- "$store" "$copy"
      systemctl start stalwart.service
      trap - EXIT
    '';
  };

  mailSecret = name: {
    file = secrets + "/${config.networking.hostName}/${name}.age";
    group = "root";
    mode = "0400";
    owner = "root";
  };

  httpPort = 8086;
  mailHost = "mail.${fleet.domain}";
  # nginx answers for the same name, and neither service should read the other's files to share its certificate.
  certificateGroup = "mail-certificate";
  maxMessageBytes = 26214400;
  reportPort = 8087;

  credentialPath = name: "/run/credentials/stalwart.service/${name}";
  fileValue = filePath: {
    "@type" = "File";
    inherit filePath;
  };
  manual = {
    "@type" = "Manual";
  };
  disabledReports = {
    "else" = "disable";
  };

  listenerPlan = pkgs.runCommand "mail-listeners.ndjson" { } ''
    grep '"object":"NetworkListener"' ${config.services.stalwart.provision.result} > "$out"
  '';

  # The channel's manual refuses to build with a page it doesn't know, and with it every system that imports the module.
  withoutManualPage =
    path:
    let
      module = import path;
    in
    lib.setDefaultModuleLocation path (
      lib.setFunctionArgs (arguments: removeAttrs (module arguments) [ "meta" ]) (lib.functionArgs module)
    );

  storeSettings = (pkgs.formats.json { }).generate "stalwart.json" config.services.stalwart.settings;

  # An empty store opens Stalwart's default listeners, nginx's port 443 among them and not the one provisioning uses.
  # Recovery mode opens a single loopback port, so the declared listeners are in place before the first real start.
  # Only the listeners: objects such as the delivery schedules extend defaults that a real start creates.
  initialiseStore = pkgs.writeShellApplication {
    name = "initialise-mail-store";
    runtimeInputs = [
      config.services.stalwart.provision.package
      pkgs.coreutils
      pkgs.curl
      pkgs.systemd
    ];
    text = ''
      # Left only by a complete run, so an interrupted one is repeated.
      marker=${lib.escapeShellArg "${dataDir}/.initialised"}
      if [[ -e $marker ]]; then
        exit
      fi

      export STALWART_URL=${lib.escapeShellArg "http://127.0.0.1:${toString httpPort}"}
      export STALWART_USER=${lib.escapeShellArg config.services.stalwart.admin.username}
      STALWART_PASSWORD="$(systemd-creds cat admin)"
      export STALWART_PASSWORD
      # stalwart-cli stops when it can't keep the server's schema somewhere, and the unit's home is read-only.
      export XDG_CACHE_HOME=/tmp

      STALWART_RECOVERY_ADMIN="$STALWART_USER:$STALWART_PASSWORD" \
        STALWART_RECOVERY_MODE=1 \
        STALWART_RECOVERY_MODE_BIND=127.0.0.1 \
        STALWART_RECOVERY_MODE_PORT=${toString httpPort} \
        ${lib.getExe config.services.stalwart.package} --config=${storeSettings} &
      server=$!
      trap 'kill -INT "$server" 2>/dev/null || true; wait "$server" || true' EXIT

      until curl --fail --silent --output /dev/null "$STALWART_URL/healthz/live"; do
        kill -0 "$server"
        sleep 0.25
      done
      stalwart-cli apply --file ${listenerPlan}

      trap - EXIT
      kill -INT "$server"
      wait "$server"
      touch "$marker"
    '';
  };

  spamRulesPlan = pkgs.writeText "mail-spam-rules-plan.json" (
    builtins.toJSON {
      "@type" = "upsert";
      object = "Task";
      matchOn = null;
      scope = null;
      value.spam-filter-rules = {
        "@type" = "SpamFilterMaintenance";
        maintenanceType = "updateRules";
      };
    }
  );

  updateSpamRules = pkgs.writeShellApplication {
    name = "update-mail-spam-rules";
    runtimeInputs = [
      config.services.stalwart.provision.package
      pkgs.systemd
    ];
    text = ''
      export STALWART_URL=${lib.escapeShellArg "http://127.0.0.1:${toString httpPort}"}
      export STALWART_USER=${lib.escapeShellArg config.services.stalwart.admin.username}
      STALWART_PASSWORD="$(systemd-creds cat mail-admin)"
      export STALWART_PASSWORD
      export XDG_CACHE_HOME=/tmp
      exec stalwart-cli apply --file ${spamRulesPlan}
    '';
  };

  mailReportAlerts = pkgs.writeText "mail-report-alerts.py" ''
    import argparse
    import hashlib
    import json
    import subprocess
    from http.server import BaseHTTPRequestHandler, HTTPServer

    EVENT_TYPES = {
        "incoming-report.dmarc-report-with-warnings": ("dmarc", "DMARC"),
        "incoming-report.tls-report-with-warnings": ("tls", "TLS"),
    }
    MAX_BODY_BYTES = 1024 * 1024
    POST_ALERT = "/run/current-system/sw/bin/post-alert"


    def deliver(host_name, event):
        kind, label = EVENT_TYPES[event["type"]]
        identity = str(event.get("id") or "")
        if not identity:
            identity = json.dumps(event, sort_keys=True, separators=(",", ":"))

        # A webhook retry keeps its event identity, so a lost HTTP response cannot post the report twice.
        digest = hashlib.sha256(identity.encode()).hexdigest()[:24]
        key = "mail-report-" + kind + "-" + digest
        details = json.dumps(
            event.get("data", {}),
            ensure_ascii=False,
            sort_keys=True,
            separators=(",", ":"),
        )
        if len(details) > 6000:
            details = details[:6000] + "…"
        message = (
            host_name + ": incoming " + label + " mail report contains warnings\n" + details
        )
        result = subprocess.run([POST_ALERT, "raise", key, message], check=False)
        return result.returncode == 0


    class ReportHandler(BaseHTTPRequestHandler):
        host_name = ""

        def answer(self, status):
            self.send_response(status)
            self.end_headers()

        def do_POST(self):
            if self.path.split("?", 1)[0] != "/reports":
                self.answer(404)
                return

            try:
                length = int(self.headers.get("Content-Length", ""))
            except ValueError:
                self.answer(400)
                return
            if length < 0:
                self.answer(400)
                return
            if length > MAX_BODY_BYTES:
                self.answer(413)
                return

            try:
                payload = json.loads(self.rfile.read(length))
            except (UnicodeDecodeError, json.JSONDecodeError):
                self.answer(400)
                return
            if not isinstance(payload, dict) or not isinstance(payload.get("events"), list):
                self.answer(400)
                return

            accepted = False
            delivered = True
            for event in payload["events"]:
                if not isinstance(event, dict) or event.get("type") not in EVENT_TYPES:
                    continue
                accepted = True
                if not deliver(self.host_name, event):
                    delivered = False

            if accepted and not delivered:
                self.answer(503)
            else:
                self.answer(204)


    def main():
        parser = argparse.ArgumentParser()
        parser.add_argument("--host-name", required=True)
        parser.add_argument("--port", required=True, type=int)
        args = parser.parse_args()
        ReportHandler.host_name = args.host_name

        server = HTTPServer(("127.0.0.1", args.port), ReportHandler)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            server.server_close()
        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';
in
{
  imports = [
    ../restic-backup
    ../nginx-edge
    (withoutManualPage "${inputs.nixpkgs-mail}/nixos/modules/services/mail/stalwart/default.nix")
    "${inputs.nixpkgs-mail}/nixos/modules/services/mail/stalwart/provision.nix"
  ];

  disabledModules = [ "services/mail/stalwart.nix" ];

  options.homelab.mail.dnsServers = lib.mkOption {
    description = ''
      Resolvers used for every Stalwart DNS lookup. Each entry has an address, a protocol (udp, tcp or tls), and an
      optional port defaulting to 53. The importing host chooses resolvers that remain usable without international
      connectivity; the base supplies no network-specific default.
    '';
    type = lib.types.nonEmptyListOf (
      lib.types.submodule {
        options = {
          address = lib.mkOption {
            description = "The resolver's IP address.";
            type = lib.types.str;
          };
          port = lib.mkOption {
            default = 53;
            description = "The resolver's port.";
            type = lib.types.port;
          };
          protocol = lib.mkOption {
            description = "The transport used for DNS requests.";
            type = lib.types.enum [
              "tcp"
              "tls"
              "udp"
            ];
          };
        };
      }
    );
  };

  config = {
    age.secrets = lib.genAttrs [
      "mail-admin"
      "mail-dkim-ed25519"
      "mail-dkim-rsa"
    ] mailSecret;

    homelab = {
      backup = {
        # RocksDB is consistent in this stopped copy; the live store is never registered as a backup path.
        folders = [ stagedStore ];
        postBackup = "${pkgs.coreutils}/bin/rm -rf -- ${lib.escapeShellArg stagedStore}";
        preBackup = "${prepareStore}/bin/prepare-mail-store";
      };

      proxy =
        lib.genAttrs
          [
            "autoconfig"
            "autodiscover"
            "mail"
            "mta-sts"
          ]
          (_: {
            clientMaxBodySize = "25m";
            logRequestTarget = true;
            port = httpPort;
          });
    };

    networking.firewall.allowedTCPPorts = [
      25
      465
      587
      993
    ];

    security.acme.certs.${mailHost} = {
      group = certificateGroup;
      # Replacing a file behind a provisioned certificate does not reparse it; restart the reader after renewal.
      postRun = ''
        ${pkgs.systemd}/bin/systemctl restart stalwart.service
      '';
      reloadServices = [ "nginx.service" ];
    };

    users.groups.${certificateGroup}.members = [
      config.services.nginx.user
      config.services.stalwart.user
    ];

    services.stalwart = {
      enable = true;

      admin = {
        enable = true;
        username = "admin";
      };

      credentials = {
        admin = config.age.secrets.mail-admin.path;
        dkim-ed25519 = config.age.secrets.mail-dkim-ed25519.path;
        dkim-rsa = config.age.secrets.mail-dkim-rsa.path;
      };

      inherit dataDir;
      package = pkgs.stalwart_1;

      provision = {
        enable = true;

        objects = {
          Application = {
            match = [ "urlPrefix" ];
            objects.webui = {
              enable = true;
              autoUpdateInterval = 3153600000000;
              # Even an explicit update request reads the package's bundle instead of replacing it from the network.
              resourceUrl = "file://${pkgs.stalwart_1.webui}/webui.zip";
              unpackDirectory = "${dataDir}/webui";
              urlPrefix = [
                "/account"
                "/admin"
              ];
            };
            reconcile = true;
          };

          Certificate = {
            match = [ "certificate" ];
            objects.mail-certificate = {
              certificate = fileValue "/var/lib/acme/${mailHost}/fullchain.pem";
              privateKey = fileValue "/var/lib/acme/${mailHost}/key.pem";
            };
            reconcile = true;
          };

          DkimSignature = {
            match = [
              "domainId"
              "selector"
            ];
            objects = {
              ed25519 = {
                "@type" = "Dkim1Ed25519Sha256";
                domainId = "#main-domain";
                privateKey = fileValue (credentialPath "dkim-ed25519");
                selector = "ed25519";
                stage = "active";
              };
              rsa = {
                "@type" = "Dkim1RsaSha256";
                domainId = "#main-domain";
                privateKey = fileValue (credentialPath "dkim-rsa");
                selector = "rsa";
                stage = "active";
              };
            };
            reconcile = true;
          };

          Domain = {
            match = [ "name" ];
            objects.main-domain = {
              enable = true;
              certificateManagement = manual;
              dkimManagement = manual;
              dnsManagement = manual;
              name = fleet.domain;
              reportAddressUri = "mailto:postmaster@${fleet.domain}";
            };
            reconcile = true;
          };

          MtaDeliverySchedule = {
            match = [ "name" ];
            objects = lib.genAttrs [ "local" "remote" ] (name: {
              inherit name;
              expiry = {
                "@type" = "Ttl";
                expire = 259200000;
              };
            });
            # Delivery-status and report schedules retain their own retry and attempt policies.
            reconcile = false;
          };

          NetworkListener = {
            match = [ "name" ];
            objects = {
              imaps = {
                bind = [ "[::]:993" ];
                implicitTls = true;
                name = "imaps";
                protocol = "imap";
              };
              management = {
                bind = [ "127.0.0.1:${toString httpPort}" ];
                implicitTls = false;
                name = "management";
                protocol = "http";
              };
              relay = {
                bind = [ "[::]:25" ];
                implicitTls = false;
                name = "relay";
                protocol = "smtp";
              };
              submission = {
                bind = [ "[::]:587" ];
                implicitTls = false;
                name = "submission";
                protocol = "smtp";
              };
              submissions = {
                bind = [ "[::]:465" ];
                implicitTls = true;
                name = "submissions";
                protocol = "smtp";
              };
            };
            # First-start defaults include protocols and public HTTP listeners that this host does not provide.
            reconcile = true;
          };

          WebHook = {
            match = [ "url" ];
            objects.mail-report-alerts = {
              enable = true;
              events = [
                "incoming-report.dmarc-report-with-warnings"
                "incoming-report.tls-report-with-warnings"
              ];
              eventsPolicy = "include";
              url = "http://127.0.0.1:${toString reportPort}/reports";
            };
            reconcile = true;
          };
        };

        singletons = {
          DmarcReportSettings.aggregateSendFrequency = disabledReports;

          DnsResolver = {
            "@type" = "Custom";
            servers = config.homelab.mail.dnsServers;
          };

          Email.maxMessageSize = maxMessageBytes;

          # Every web request comes through nginx, which overwrites the header; a ban must hit the guesser, not nginx.
          Http.clientIpSource = "xForwardedFor";
          MtaStageData.maxMessageSize."else" = toString maxMessageBytes;
          MtaSts.mode = "testing";

          ReportSettings = {
            inboundReportAddresses = [
              "dmarc@${fleet.domain}"
              "postmaster@${fleet.domain}"
            ];
            inboundReportForwarding = false;
          };

          SpamPyzor.enable = false;

          # A failed rule download leaves the installed rules and local mail service untouched.
          SpamSettings.spamFilterRulesUrl = "https://github.com/stalwartlabs/spam-filter/releases/latest/download/spam-filter-rules.json.gz";

          SystemSettings = {
            defaultCertificateId = "#mail-certificate";
            defaultDomainId = "#main-domain";
            defaultHostname = mailHost;
            mailExchangers = [
              {
                hostname = mailHost;
                priority = 10;
              }
            ];
          };

          TlsReportSettings.sendFrequency = disabledReports;
        };

        urls = [ "http://127.0.0.1:${toString httpPort}" ];
      };

      url = "https://${mailHost}";
    };

    systemd = {
      services = {
        stalwart.serviceConfig.ExecStartPre = [ (lib.getExe initialiseStore) ];

        mail-report-alerts = {
          description = "Deliver warning-bearing mail reports to the alerts room";
          after = [ "network.target" ];
          before = [ "stalwart.service" ];
          wantedBy = [ "multi-user.target" ];
          # The alert token is root-only; this loopback endpoint can emit only the two report-warning alerts.
          serviceConfig = {
            ExecStart = "${pkgs.python3}/bin/python3 ${mailReportAlerts} --host-name ${config.networking.hostName} --port ${toString reportPort}";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            ReadWritePaths = [ "/var/lib/alerts" ];
            Restart = "on-failure";
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
              "AF_UNIX"
            ];
          };
        };

        mail-spam-rules = {
          description = "Schedule a refresh of Stalwart's spam-filter rules";
          after = [ "stalwart.service" ];
          requires = [ "stalwart.service" ];
          serviceConfig = {
            ExecStart = "${updateSpamRules}/bin/update-mail-spam-rules";
            LoadCredential = [ "mail-admin:${config.age.secrets.mail-admin.path}" ];
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            Type = "oneshot";
          };
        };
      };

      timers.mail-spam-rules = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true;
          RandomizedDelaySec = "30m";
        };
      };
    };
  };
}
