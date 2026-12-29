{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.devbox;

  # Allocating from the sorted box names keeps the host-side listeners unique without a second registry of people.
  accessByPerson = lib.listToAttrs (
    lib.imap0 (
      index: person:
      lib.nameValuePair person {
        browserProxyPort = 16080 + index;
        browserSignInPort = 4190 + index;
        sessionProxyPort = 3773 + index;
        sessionSignInPort = 4290 + index;
        tunnelProxyPort = 19443 + index;
      }
    ) (lib.attrNames cfg.boxes)
  );

  browserPort = 6080;
  cdpPort = 9222;
  display = ":99";
  sessionPort = 3773;
  tunnelPort = 9443;
  vncPort = 5900;
  # Where a laptop's tunnel puts its box's session server; not 3773, which the desktop app's own server may hold.
  laptopPort = 13773;

  userService = person: description: execStart: {
    inherit description;
    serviceConfig = {
      ExecStart = execStart;
      Restart = "always";
      RestartSec = 2;
      User = person;
      WorkingDirectory = "/home/${person}";
    };
    wantedBy = [ "multi-user.target" ];
  };

  containerModule =
    { devbox, ... }:
    let
      person = devbox.user;
      inherit (devbox) home;
      browserProfile = "${home}/.local/share/agent-browser";
      tunnelUsers = "${home}/.config/chisel-server/users.json";

      sessionsConnect = pkgs.writeShellApplication {
        name = "sessions-connect";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
          pkgs.qrencode
          pkgs.t3code
        ];
        text = ''
          pair() {
            t3 auth pairing create --ttl 15m --base-url "$1" --json | jq -re .pairUrl
          }

          case "''${1:-}" in
            phone)
              page=https://sessions-${person}.${fleet.domain}
              link=$(pair "$page")
              echo "1. On the phone, open $page and sign in."
              echo "2. Then scan this, or open the link below. It works once, for 15 minutes."
              qrencode -t ansiutf8 "$link"
              echo "$link"
              ;;
            laptop)
              link=$(pair http://127.0.0.1:${toString laptopPort})
              echo "The laptop's tunnel runs by itself. In its t3code app: Settings, Environments, Add environment."
              echo "Paste this within 15 minutes:"
              echo
              echo "   $link"
              ;;
            *)
              echo "usage: sessions-connect phone|laptop" >&2
              exit 2
              ;;
          esac
        '';
      };
    in
    {
      environment = {
        etc = {
          # Chrome is the agents' controlled browser, not a person's reporting-enabled daily profile.
          "opt/chrome/policies/managed/devbox.json".text = builtins.toJSON {
            MetricsReportingEnabled = false;
          };
          # Direct pairing and Nix updates replace the hosted relay, reporting and update paths.
          "t3code/policy.json".text = builtins.toJSON {
            limits = {
              connect = false;
              telemetry = false;
              updates = {
                mode = "off";
              };
            };
            organization = "devbox";
            schemaVersion = 1;
          };
        };
        systemPackages = [
          pkgs.t3code
          sessionsConnect
        ];
      };

      fonts.packages = [
        pkgs.dejavu_fonts
        pkgs.liberation_ttf
        pkgs.noto-fonts
        pkgs.noto-fonts-cjk-sans
        pkgs.noto-fonts-color-emoji
      ];

      homelab.agentBrowser = {
        cdpUrl = "http://127.0.0.1:${toString cdpPort}";
        pageUrl = "https://browser-${person}.${fleet.domain}/vnc.html?autoconnect=1&resize=scale";
      };

      networking.firewall.allowedTCPPorts = [
        sessionPort
        browserPort
        tunnelPort
      ];

      # The box's own unfree exceptions: Chrome for browsing and the skill set the agent runtime mounts.
      nixpkgs.config.allowUnfreePackages = [
        "anthropic-skills"
        "google-chrome"
      ];

      systemd = {
        services = {
          # Only the display crosses the container link; agent debugging clients use CDP on box loopback.
          devbox-browser =
            (userService person "Chrome for this box's agents" (
              lib.concatStringsSep " " [
                (lib.getExe pkgs.google-chrome)
                "--user-data-dir=${browserProfile}"
                "--remote-debugging-port=${toString cdpPort}"
                "--no-first-run"
                "--no-default-browser-check"
                "--password-store=basic"
                "--hide-crash-restore-bubble"
                "--window-position=0,0"
                "--window-size=1920,1080"
                # Without it Chrome takes the virtual screen's 100 dpi for a scale of 1.047, and its window overflows it.
                "--force-device-scale-factor=1"
              ]
            ))
            // {
              after = [ "devbox-display.service" ];
              environment.DISPLAY = display;
              requires = [ "devbox-display.service" ];
            };

          devbox-display =
            userService person "Virtual display for the agent browser"
              "${pkgs.xvfb}/bin/Xvfb ${display} -screen 0 1920x1080x24 -nolisten tcp";

          devbox-novnc =
            (userService person "noVNC bridge for the agent browser"
              "${pkgs.python3Packages.websockify}/bin/websockify --web ${pkgs.novnc}/share/webapps/novnc ${devbox.address}:${toString browserPort} 127.0.0.1:${toString vncPort}"
            )
            // {
              after = [ "devbox-vnc.service" ];
              requires = [ "devbox-vnc.service" ];
            };

          # A non-loopback bind makes t3code require paired-device sessions instead of trusting local browsers.
          devbox-sessions =
            (userService person "Persistent agent sessions for this box"
              "${lib.getExe' pkgs.t3code "t3"} serve --host 0.0.0.0 --port ${toString sessionPort} --no-browser"
            )
            // {
              after = [ "network-online.target" ];
              wants = [ "network-online.target" ];
            };

          # Each box needs its own listener and a person-owned live authfile; the stock module provides one dynamic-user system instance.
          # Its path unit starts it once the owner has written the authfile: until then no client may connect.
          devbox-tunnel =
            (userService person "Reverse tunnel for this box owner's machines"
              "${lib.getExe' pkgs.chisel "chisel"} server --host ${devbox.address} --port ${toString tunnelPort} --reverse --socks5 --authfile ${tunnelUsers}"
            )
            // {
              after = [ "network-online.target" ];
              wantedBy = [ ];
              wants = [ "network-online.target" ];
            };

          devbox-vnc =
            (userService person "VNC view of the agent browser"
              "${lib.getExe pkgs.x11vnc} -display ${display} -rfbport ${toString vncPort} -localhost -shared -forever -nopw -quiet"
            )
            // {
              after = [ "devbox-display.service" ];
              environment.DISPLAY = display;
              requires = [ "devbox-display.service" ];
            };
        };

        paths.devbox-tunnel = {
          pathConfig.PathExists = tunnelUsers;
          wantedBy = [ "multi-user.target" ];
        };

        tmpfiles.rules = [
          "d ${home}/.config 0755 ${person} users - -"
          "d ${home}/.config/chisel-server 0700 ${person} users - -"
        ];
      };
    };

  forwardService =
    {
      bindAddress,
      containerName,
      destination,
      listenPort,
    }:
    {
      after = [ "container@${containerName}.service" ];
      description = "Forward a host port to a devbox listener";
      requires = [ "container@${containerName}.service" ];
      serviceConfig = {
        AmbientCapabilities = "";
        CapabilityBoundingSet = "";
        DynamicUser = true;
        ExecStart = "${lib.getExe pkgs.socat} TCP4-LISTEN:${toString listenPort},bind=${bindAddress},reuseaddr,fork TCP4:${destination}";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        Restart = "always";
        RestartSec = 2;
        # socat leaves with this when it is stopped, as it is with the box: not a failure to tell anyone about.
        SuccessExitStatus = 143;
      };
      wantedBy = [ "multi-user.target" ];
    };

  browserName = person: "browser-${person}";
  sessionsName = person: "sessions-${person}";

  # Both pages act as their person, so the proxy names that one person itself: a slip in a Kanidm group must not open
  # them to anyone else. The two share the person's one Kanidm client.
  pageSignIn =
    {
      name,
      person,
      port,
    }:
    let
      client = browserName person;
      origin = "https://${name}.${fleet.domain}";
    in
    {
      after = [
        "network-online.target"
        "nginx.service"
      ];
      description = "Kanidm sign-in in front of ${name}";
      script = ''
        # A key of its own, made once, so sessions survive a restart.
        [[ -s $STATE_DIRECTORY/cookie ]] ||
          (umask 077; head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '\n' > "$STATE_DIRECTORY/cookie")
        exec ${lib.getExe pkgs.oauth2-proxy} ${
          lib.escapeShellArgs [
            "--provider=oidc"
            "--oidc-issuer-url=https://login.${fleet.domain}/oauth2/openid/${client}"
            "--client-id=${client}"
            "--redirect-url=${origin}/oauth2/callback"
            "--code-challenge-method=S256"
            "--scope=openid profile email"
            "--oidc-email-claim=preferred_username"
            "--insecure-oidc-allow-unverified-email=true"
            "--authenticated-emails-file=${pkgs.writeText "${name}-people" "${person}\n"}"
            "--skip-provider-button=true"
            "--http-address=127.0.0.1:${toString port}"
            "--reverse-proxy=true"
            "--trusted-proxy-ip=127.0.0.1"
            "--upstream=static://202"
            "--cookie-secure=true"
            "--cookie-httponly=true"
            # Without it the way back to the page after a sign-in, with its options, is refused.
            "--whitelist-domain=${name}.${fleet.domain}"
          ]
        } \
          --client-secret-file="$CREDENTIALS_DIRECTORY/client" \
          --cookie-secret-file="$STATE_DIRECTORY/cookie"
      '';
      serviceConfig = {
        DynamicUser = true;
        LoadCredential = [ "client:${config.age.secrets."kanidm-${client}".path}" ];
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        Restart = "always";
        # It asks Kanidm for its settings at start, and Kanidm can be on a machine that is still booting.
        RestartSec = 5;
        StateDirectory = "${name}-sign-in";
      };
      startLimitIntervalSec = 0;
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
    };

  signInGate =
    port:
    let
      proxy = "http://127.0.0.1:${toString port}";
      headers = ''
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
      '';
    in
    {
      locations = {
        "/".extraConfig = lib.mkAfter ''
          auth_request /oauth2/auth;
          error_page 401 = @sign-in;
        '';
        "= /oauth2/auth" = {
          extraConfig = ''
            internal;
            ${headers}
            proxy_pass_request_body off;
            proxy_set_header Content-Length "";
          '';
          proxyPass = proxy;
          recommendedProxySettings = false;
        };
        "@sign-in" = {
          extraConfig = ''
            # The way back goes in a header, where an address with several parameters stays whole.
            rewrite ^ /oauth2/start? break;
            ${headers}
            proxy_method GET;
            proxy_pass_request_body off;
            proxy_set_header Content-Length "";
            proxy_set_header X-Auth-Request-Redirect $scheme://$host$request_uri;
          '';
          proxyPass = proxy;
          recommendedProxySettings = false;
        };
        "^~ /oauth2/" = {
          extraConfig = ''
            ${headers}
            proxy_buffer_size 16k;
            proxy_buffers 4 16k;
          '';
          proxyPass = proxy;
          recommendedProxySettings = false;
        };
      };
    };

  # A browser asks for these without the sign-in's cookie, and without them a phone can't install the page as an app.
  # Each goes on under its fixed name: forwarding what the client wrote would let a crafted path through to other routes.
  installFiles = port: {
    locations = lib.listToAttrs (
      map
        (
          file:
          lib.nameValuePair "= /${file}" {
            extraConfig = ''
              limit_except GET { deny all; }
            '';
            proxyPass = "http://127.0.0.1:${toString port}/${file}";
          }
        )
        [
          "apple-touch-icon.png"
          "favicon-32x32.png"
          "icon-192x192.png"
          "icon-512x512.png"
          "manifest.webmanifest"
        ]
    );
  };

  sessionProxyPorts = lib.mapAttrsToList (
    person: _: accessByPerson.${person}.sessionProxyPort
  ) cfg.boxes;
  sessionSources = cfg.sessionSourceNetworks;
  nftSet = values: "{ ${lib.concatStringsSep ", " values} }";
in
{
  options.homelab.devbox.sessionSourceNetworks = lib.mkOption {
    default = [ ];
    description = ''
      IPv4 CIDR networks whose clients may reach the per-box session forwarding ports. The host sets its permitted
      home networks and VPN client network. An empty list leaves every session forwarding port closed.
    '';
    type = lib.types.listOf lib.types.str;
  };

  config = {
    age.secrets = lib.mapAttrs' (
      person: _:
      lib.nameValuePair "kanidm-${browserName person}" {
        file = secrets + "/shared/kanidm-${browserName person}.age";
        # On the sign-in host Kanidm reads it too; the proxy gets its copy through systemd.
        group = lib.mkDefault "root";
        mode = lib.mkDefault "0400";
        owner = lib.mkDefault "root";
      }
    ) cfg.boxes;

    homelab = {
      devbox.containerModules = [ containerModule ];
      proxy = lib.concatMapAttrs (
        person: _:
        let
          access = accessByPerson.${person};
        in
        {
          "browser-${person}" = {
            clientMaxBodySize = "1";
            extraConfig = ''
              proxy_read_timeout 3600s;
            '';
            port = access.browserProxyPort;
          };
          # The session server runs any command as its person, so the sign-in stands in front of every route but the few
          # fixed files installFiles names. The apps can't pass it and use the tunnel; this is for browsers.
          "sessions-${person}" = {
            clientMaxBodySize = "100m";
            extraConfig = ''
              proxy_read_timeout 3600s;
              proxy_send_timeout 3600s;
              proxy_buffering off;
            '';
            port = access.sessionProxyPort;
          };
          "tunnel-${person}" = {
            clientMaxBodySize = "1";
            extraConfig = ''
              proxy_read_timeout 3600s;
              proxy_send_timeout 3600s;
              proxy_buffering off;
            '';
            port = access.tunnelProxyPort;
          };
        }
      ) cfg.boxes;
    };

    networking = {
      firewall.allowedTCPPorts = sessionProxyPorts;
      # Pairing remains necessary, but paired sessions are not a public service: only the host's named networks reach the listeners.
      nftables.tables.devbox-sessions = {
        content = ''
          chain input {
            type filter hook input priority filter; policy accept;
          ${lib.optionalString (sessionProxyPorts != [ ]) ''
            # nginx, behind the sign-in.
            iifname "lo" tcp dport ${nftSet (map toString sessionProxyPorts)} accept
          ''}
          ${lib.optionalString (sessionProxyPorts != [ ] && sessionSources != [ ]) ''
            tcp dport ${nftSet (map toString sessionProxyPorts)} ip saddr ${nftSet sessionSources} accept
          ''}
          ${lib.optionalString (sessionProxyPorts != [ ]) ''
            tcp dport ${nftSet (map toString sessionProxyPorts)} drop
          ''}
          }
        '';
        family = "inet";
      };
    };

    services.nginx.virtualHosts = lib.concatMapAttrs (person: _: {
      "${browserName person}.${fleet.domain}" = signInGate accessByPerson.${person}.browserSignInPort;
      "${sessionsName person}.${fleet.domain}" = lib.mkMerge [
        (signInGate accessByPerson.${person}.sessionSignInPort)
        (installFiles accessByPerson.${person}.sessionProxyPort)
      ];
    }) cfg.boxes;

    systemd.services = lib.concatMapAttrs (
      person: box:
      let
        access = accessByPerson.${person};
      in
      {
        "devbox-browser-${person}-sign-in" = pageSignIn {
          inherit person;
          name = browserName person;
          port = access.browserSignInPort;
        };
        "devbox-sessions-${person}-sign-in" = pageSignIn {
          inherit person;
          name = sessionsName person;
          port = access.sessionSignInPort;
        };
        "devbox-browser-${person}-forward" = forwardService {
          bindAddress = "127.0.0.1";
          inherit (box) containerName;
          destination = "${box.address}:${toString browserPort}";
          listenPort = access.browserProxyPort;
        };
        "devbox-sessions-${person}-forward" = forwardService {
          bindAddress = "0.0.0.0";
          inherit (box) containerName;
          destination = "${box.address}:${toString sessionPort}";
          listenPort = access.sessionProxyPort;
        };
        "devbox-tunnel-${person}-forward" = forwardService {
          bindAddress = "127.0.0.1";
          inherit (box) containerName;
          destination = "${box.address}:${toString tunnelPort}";
          listenPort = access.tunnelProxyPort;
        };
      }
    ) cfg.boxes;
  };
}
