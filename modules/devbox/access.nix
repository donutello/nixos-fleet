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
        sessionProxyPort = 3773 + index;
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
        systemPackages = [ pkgs.t3code ];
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
      };
      wantedBy = [ "multi-user.target" ];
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
      lib.nameValuePair "devbox-browser-${person}" {
        file = secrets + "/${config.networking.hostName}/devbox-browser-${person}.age";
        group = config.services.nginx.group;
        mode = "0400";
        owner = config.services.nginx.user;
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

    services.nginx.virtualHosts = lib.mapAttrs' (
      person: _:
      lib.nameValuePair "browser-${person}.${fleet.domain}" {
        basicAuthFile = config.age.secrets."devbox-browser-${person}".path;
      }
    ) cfg.boxes;

    systemd.services = lib.concatMapAttrs (
      person: box:
      let
        access = accessByPerson.${person};
      in
      {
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
