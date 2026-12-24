{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  agentSiteMapDirectory = "/var/lib/agent-sites/nginx";
  agentSiteMapFile = "${agentSiteMapDirectory}/upstreams.conf";

  proxyType = lib.types.submodule {
    options = {
      clientMaxBodySize = lib.mkOption {
        description = "The upload ceiling enforced by nginx before the request body is proxied.";
        type = lib.types.str;
      };
      extraConfig = lib.mkOption {
        default = "";
        description = "Additional location directives for service-specific streaming, buffering or timeout behaviour.";
        type = lib.types.lines;
      };
      logRequestTarget = lib.mkOption {
        default = false;
        description = "Whether the log shows each request's path. Leave it out where a path can be a private link or carry a secret. Query strings are never logged.";
        type = lib.types.bool;
      };
      port = lib.mkOption {
        description = "The service's loopback TCP port.";
        type = lib.types.port;
      };
      tokenOwnerVariable = lib.mkOption {
        default = null;
        description = "An nginx variable containing only the authenticated token owner's name. Basic authentication uses $remote_user when this is null.";
        type = lib.types.nullOr (lib.types.strMatching "\\$[A-Za-z0-9_]+");
      };
    };
  };

  cfg = config.homelab;
  isAgentSitesHost = config.networking.hostName == fleet.agentSites.host;
  agentSitesWildcard = "*.${fleet.agentSites.domain}";

  identityOrRemoteUser = value: if value == null then "$remote_user" else value;
  requestFields =
    withPath:
    if withPath then "$request_method $uri $server_protocol" else "$request_method $server_protocol";
  logFormat = name: identity: withPath: ''
    log_format ${name} '$remote_addr $host "${requestFields withPath}" $status $time_iso8601 $request_time ${identity}';
  '';

  # A client must not be able to prefix a forged address to the forwarding chain. Locations carry the complete header set because nginx drops inherited proxy headers when a location adds its own.
  proxyHeaders = ''
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-Host $host;
    proxy_set_header X-Forwarded-Server $hostname;
    proxy_set_header Forwarded "";
    # Nothing here is behind Cloudflare, and programs that know it believe a visitor's own claim about their address.
    proxy_set_header CF-Connecting-IP "";
  '';

  proxyLogFormats = lib.mapAttrsToList (
    name: site:
    logFormat "proxy-${name}" (identityOrRemoteUser site.tokenOwnerVariable) site.logRequestTarget
  ) cfg.proxy;

  proxyHosts = lib.mapAttrs' (
    name: site:
    lib.nameValuePair "${name}.${fleet.domain}" {
      enableACME = true;
      extraConfig = ''
        access_log /var/log/nginx/access.log proxy-${name};
      '';
      forceSSL = true;
      locations."/" = {
        extraConfig = ''
          ${proxyHeaders}
          client_max_body_size ${site.clientMaxBodySize};
          ${site.extraConfig}
        '';
        proxyPass = "http://127.0.0.1:${toString site.port}";
        proxyWebsockets = true;
        recommendedProxySettings = false;
      };
    }
  ) cfg.proxy;

  certificateExpiry = pkgs.writeShellApplication {
    name = "certificate-expiry";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.openssl
    ];
    text = ''
      expiring=0
      shopt -s nullglob

      for directory in /var/lib/acme/*; do
        [ -d "$directory" ] || continue
        certificate="$directory/fullchain.pem"
        [ -f "$certificate" ] || continue
        name="$(basename "$directory")"

        # A fresh installation's local placeholder must not be mistaken for a publicly issued certificate nearing expiry.
        if [ ! -e "$directory/acme-success" ]; then
          printf 'certificate %s is preliminary and has not been issued by the CA\n' "$name"
          continue
        fi

        if ! end_date="$(openssl x509 -in "$certificate" -noout -enddate)"; then
          printf 'certificate %s cannot be read\n' "$name" >&2
          exit 1
        fi

        if ! openssl x509 -in "$certificate" -noout -checkend 1209600; then
          printf 'certificate %s has less than 30 days left: %s\n' "$name" "$end_date"
          expiring=1
        fi
      done

      exit "$expiring"
    '';
  };
in
{
  imports = [ ../matrix-alerts ];

  options = {
    homelab = {
      agentSites = {
        identityVariable = lib.mkOption {
          default = null;
          description = "An nginx variable containing only the authenticated viewer's name, supplied by the sites-login module; null logs Basic authentication's $remote_user.";
          type = lib.types.nullOr (lib.types.strMatching "\\$[A-Za-z0-9_]+");
        };
        mapFile = lib.mkOption {
          default = agentSiteMapFile;
          description = ''
            The filtered routing map written by site-sync. Each line is a validated `<name>.${fleet.agentSites.domain}` key and the `unix:<socket>:` its site listens on, terminated by a semicolon. The writer creates a temporary sibling without a `.conf` suffix, renames it onto this path as root with group ${config.services.nginx.group} and mode 0640, then reloads nginx. The box never writes this file.
          '';
          readOnly = true;
          type = lib.types.str;
        };
        portRange = {
          from = lib.mkOption {
            default = 49152;
            description = "First TCP port site-sync may place in the routing map.";
            readOnly = true;
            type = lib.types.port;
          };
          to = lib.mkOption {
            default = 65535;
            description = "Last TCP port site-sync may place in the routing map.";
            readOnly = true;
            type = lib.types.port;
          };
        };
      };
      proxy = lib.mkOption {
        default = { };
        description = "Services published as <name>.<domain> from a loopback port, with TLS, WebSockets and a mandatory per-service upload limit.";
        type = lib.types.attrsOf proxyType;
      };
    };
    services.nginx.virtualHosts = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          enableACME = lib.mkDefault true;
          forceSSL = lib.mkDefault true;
        }
      );
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = lib.all (name: builtins.match "[a-z0-9]+(-[a-z0-9]+)*" name != null) (
            lib.attrNames cfg.proxy
          );
          message = "homelab.proxy entry names must be lower-case DNS labels in kebab-case.";
        }
      ];

      networking.firewall.allowedTCPPorts = [
        80
        443
      ];

      security.acme = {
        acceptTerms = true;
        defaults.email = fleet.certificateContact;
      };

      services.nginx = {
        enable = true;
        enableReload = true;
        commonHttpConfig = ''
          ${logFormat "fleet" "$remote_user" false}
          ${lib.concatStringsSep "\n" proxyLogFormats}
          access_log /var/log/nginx/access.log fleet;
        '';
        recommendedProxySettings = true;
        recommendedTlsSettings = true;
        virtualHosts = proxyHosts // {
          # An unknown HTTP name must be closed too; an empty fallback would otherwise answer with nginx's own page.
          "_" = {
            enableACME = false;
            default = true;
            forceSSL = false;
            locations."/".return = 444;
            rejectSSL = true;
          };
        };
      };

      systemd = {
        services.certificate-expiry = {
          description = "Fail when an issued certificate has less than 30 days left";
          serviceConfig = {
            ExecStart = "${certificateExpiry}/bin/certificate-expiry";
            Type = "oneshot";
          };
        };
        timers.certificate-expiry = {
          timerConfig = {
            OnCalendar = "daily";
            Persistent = true;
          };
          wantedBy = [ "timers.target" ];
        };
      };
    }

    (lib.mkIf isAgentSitesHost {
      age.secrets.certificate-dns = {
        file = secrets + "/${config.networking.hostName}/certificate-dns.age";
        group = "root";
        mode = "0400";
        owner = "root";
      };

      security.acme.certs.${fleet.agentSites.domain} = {
        credentialFiles.DESEC_TOKEN_FILE = config.age.secrets.certificate-dns.path;
        dnsProvider = "desec";
        domain = agentSitesWildcard;
        # A home router that sends the provider's names through its proxy answers for the provider's servers from a cache,
        # so asking them whether the record is there fails. Let's Encrypt asks from outside; the wait lets it get there.
        extraLegoFlags = [ "--dns.propagation.wait=120s" ];
        group = config.services.nginx.group;
        reloadServices = [ "nginx.service" ];
      };

      services.nginx = {
        commonHttpConfig = ''
          ${logFormat "agent-sites" (identityOrRemoteUser cfg.agentSites.identityVariable) false}

          # The glob permits an empty initial map; atomic replacement followed by a reload prevents partially written routes from being read.
          map $host $agent_site_upstream {
            default "";
            include ${agentSiteMapDirectory}/*.conf;
          }
        '';
        virtualHosts.${agentSitesWildcard} = {
          enableACME = false;
          extraConfig = ''
            access_log /var/log/nginx/access.log agent-sites;
          '';
          forceSSL = true;
          locations."/" = {
            extraConfig = ''
              if ($agent_site_upstream = "") {
                return 404;
              }
              ${proxyHeaders}
            '';
            proxyPass = "http://$agent_site_upstream";
            proxyWebsockets = true;
            recommendedProxySettings = false;
          };
          useACMEHost = fleet.agentSites.domain;
        };
      };

      systemd.tmpfiles.rules = [
        "d ${agentSiteMapDirectory} 0750 root ${config.services.nginx.group} -"
      ];
    })
  ];
}
