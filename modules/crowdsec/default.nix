{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  hostName = config.networking.hostName;
  matchingSites = lib.attrValues (
    lib.filterAttrs (_: site: lib.hasAttr hostName site.addresses) fleet.sites
  );
  site = lib.head matchingSites;
  serverAddress = site.addresses.${hostName}.address;
  routerAddress = site.addresses.${site.router}.address;
  lapiPort = 8080;
  syslogPort = 1514;

  authFailureNode = pattern: {
    grok = {
      apply_on = "message";
      inherit pattern;
    };
    statics = [
      {
        meta = "log_type";
        value = "auth_failed";
      }
    ];
  };

  cfg = config.services.crowdsec;
  credentialsPath = cfg.settings.config.api.client.credentials_path;

  # The stock setup refreshes the hub before registering the engine. Configuration-installed rules need only the local client registration.
  localSetup = pkgs.writeShellApplication {
    name = "crowdsec-local-setup";
    runtimeInputs = [
      cfg.package
      pkgs.coreutils
    ];
    text = ''
      # The engine wants an index of the hub even though nothing comes from there.
      index=/var/lib/crowdsec/data/hub/.index.json
      if [ ! -s "$index" ]; then
        mkdir -p "$(dirname "$index")"
        echo '{}' > "$index"
      fi
      if [ ! -s ${lib.escapeShellArg credentialsPath} ]; then
        cscli machines add ${lib.escapeShellArg cfg.name} --auto --file ${lib.escapeShellArg credentialsPath}
      fi
    '';
  };
in
{
  # Only the site's router may submit logs or enrol for decisions; this engine runs no firewall bouncer of its own.
  networking.firewall.extraInputRules = ''
    ip saddr ${routerAddress} tcp dport ${toString lapiPort} accept
    ip saddr ${routerAddress} udp dport ${toString syslogPort} accept
  '';

  services.crowdsec = {
    enable = true;
    autoUpdateService = false;
    extraGroups = [ "nginx" ];
    readOnlyPaths = [ "/var/log/nginx" ];
    settings = {
      acquisitions = [
        {
          journalctl_filter = [ "_SYSTEMD_UNIT=sshd.service" ];
          labels.type = "syslog";
          source = "journalctl";
        }
        {
          filenames = [ "/var/log/nginx/access.log" ];
          labels.type = "nginx";
          source = "file";
        }
        # The syslog datasource has no TCP listener.
        {
          labels.type = "syslog";
          listen_addr = serverAddress;
          listen_port = syslogPort;
          source = "syslog";
        }
      ];
      config = {
        api.server = {
          listen_uri = "${serverAddress}:${toString lapiPort}";
          online_client.credentials_path = null;
        };
        prometheus.enabled = false;
      };
      console = {
        configuration = {
          share_context = false;
          share_custom = false;
          share_manual_decisions = false;
          share_tainted = false;
        };
        enrollKeyFile = null;
      };
      parsers = {
        s00Raw = [
          {
            filter = "evt.Line.Labels.type == 'syslog'";
            name = "fleet/syslog-logs";
            nodes = [
              {
                grok = {
                  apply_on = "Line.Raw";
                  pattern = "^%{SYSLOGTIMESTAMP:timestamp} %{SYSLOGHOST:logsource} %{WORD:facility}\.%{WORD:severity} %{SYSLOGPROG}: %{GREEDYDATA:message}$";
                };
              }
              {
                grok = {
                  apply_on = "Line.Raw";
                  pattern = "^%{SYSLOGLINE}";
                };
              }
            ];
            onsuccess = "next_stage";
          }
          {
            filter = "evt.Line.Labels.type == 'nginx'";
            name = "fleet/non-syslog";
            onsuccess = "next_stage";
            statics = [
              {
                expression = "evt.Line.Raw";
                parsed = "message";
              }
              {
                expression = "evt.Line.Labels.type";
                parsed = "program";
              }
            ];
          }
        ];
        s01Parse = [
          {
            filter = "evt.Parsed.program in ['sshd', 'sshd-session']";
            name = "fleet/sshd-logs";
            nodes = map authFailureNode [
              "Failed password for invalid user %{DATA:sshd_user} from %{IP:sshd_client_ip} port %{NUMBER:sshd_client_port} ssh2"
              "Failed password for %{DATA:sshd_user} from %{IP:sshd_client_ip} port %{NUMBER:sshd_client_port} ssh2"
              "Invalid user %{DATA:sshd_user} from %{IP:sshd_client_ip}"
              # With passwords off, this is all that a guess at an existing name leaves in the log.
              "(Connection (closed|reset) by|Disconnected from) authenticating user %{DATA:sshd_user} %{IP:sshd_client_ip} port %{NUMBER:sshd_client_port} \\[preauth\\]"
              "error: maximum authentication attempts exceeded for %{DATA:sshd_user} from %{IP:sshd_client_ip} port %{NUMBER:sshd_client_port} ssh2"
            ];
            onsuccess = "next_stage";
            statics = [
              {
                meta = "service";
                value = "ssh";
              }
              {
                expression = "evt.Parsed.sshd_client_ip";
                meta = "source_ip";
              }
            ];
          }
          {
            filter = "evt.Parsed.program == 'dropbear'";
            name = "fleet/dropbear-logs";
            nodes = map authFailureNode [
              "Bad password attempt for '%{DATA:dropbear_user}' from %{IP:dropbear_client_ip}:%{NUMBER:dropbear_client_port}"
              "Login attempt for nonexistent user%{GREEDYDATA:dropbear_user} from %{IP:dropbear_client_ip}:%{NUMBER:dropbear_client_port}"
            ];
            onsuccess = "next_stage";
            statics = [
              {
                meta = "service";
                value = "ssh";
              }
              {
                expression = "evt.Parsed.dropbear_client_ip";
                meta = "source_ip";
              }
            ];
          }
          # The fleet's web logs are not combined logs; these fields are what HTTP detection and grouping consume.
          {
            filter = "evt.Parsed.program == 'nginx'";
            name = "fleet/nginx-logs";
            nodes = [
              {
                grok = {
                  apply_on = "message";
                  pattern = "^%{IPORHOST:remote_addr} %{NOTSPACE:target_fqdn} \"%{WORD:verb}( %{DATA:request})? HTTP/%{NUMBER:http_version}\" %{NUMBER:status} %{TIMESTAMP_ISO8601:time_iso8601} %{NUMBER:request_time}( %{NOTSPACE:log_identity})?$";
                };
              }
            ];
            onsuccess = "next_stage";
            statics = [
              {
                meta = "log_type";
                value = "http_access-log";
              }
              {
                meta = "service";
                value = "http";
              }
              {
                expression = "evt.Parsed.remote_addr";
                meta = "source_ip";
              }
              {
                expression = "evt.Parsed.status";
                meta = "http_status";
              }
              {
                expression = "evt.Parsed.request";
                meta = "http_path";
              }
              {
                expression = "evt.Parsed.verb";
                meta = "http_verb";
              }
              {
                expression = "evt.Parsed.target_fqdn";
                meta = "target_fqdn";
              }
              {
                expression = "evt.Parsed.time_iso8601";
                target = "evt.StrTime";
              }
            ];
          }
        ];
      };
      # Local rule items change only with the configuration.
      scenarios = [
        {
          blackhole = "1m";
          capacity = 5;
          description = "Detect repeated SSH authentication failures";
          filter = "evt.Meta.service == 'ssh' && evt.Meta.log_type == 'auth_failed' && evt.Meta.source_ip != ''";
          groupby = "evt.Meta.source_ip";
          labels = {
            behavior = "ssh:bruteforce";
            confidence = 3;
            remediation = true;
            service = "ssh";
            spoofable = 0;
          };
          leakspeed = "10s";
          name = "fleet/ssh-bruteforce";
          type = "leaky";
        }
        {
          capacity = 10;
          description = "Detect repeated HTTP error responses from one client";
          filter = "evt.Meta.service == 'http' && evt.Meta.log_type == 'http_access-log' && evt.Meta.http_status in ['400', '401', '403', '404'] && evt.Meta.source_ip != ''";
          groupby = "evt.Meta.source_ip + '/' + evt.Meta.target_fqdn";
          labels = {
            behavior = "http:scan";
            confidence = 2;
            remediation = true;
            service = "http";
            spoofable = 0;
          };
          leakspeed = "10s";
          name = "fleet/http-probing";
          type = "leaky";
        }
      ];
    };
  };

  systemd.services.crowdsec-setup.serviceConfig.ExecStart = lib.mkForce [
    ""
    "${localSetup}/bin/crowdsec-local-setup"
  ];
}
