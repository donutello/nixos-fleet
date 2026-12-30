# Keeps a workstation's t3code app connected to its person's box from anywhere, without a VPN.
{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.sessionsTunnel;
  key = "%h/.ssh/devbox_%u_ed25519";

  ports = lib.mapAttrs (_: person: person.boxSshPort) (
    lib.filterAttrs (_: person: person ? boxSshPort) fleet.people
  );

  # The box's SSH as the internet sees it, unless this machine's network has a way of its own.
  destination =
    if cfg.via != null then
      "endpoint=${cfg.via.host} port=${toString cfg.via.port}"
    else
      ''
        endpoint=sessions-$person.${fleet.domain}
        case $person in
          ${lib.concatStrings (
            lib.mapAttrsToList (name: port: "${name}) port=${toString port} ;;\n  ") ports
          )}
          *) echo "sessions-tunnel: $person has no box" >&2; exit 0 ;;
        esac
      '';

  forwards = lib.concatStringsSep " " (
    lib.mapAttrsToList (
      local: remote: "-L 127.0.0.1:${local}:127.0.0.1:${toString remote}"
    ) cfg.forwards
  );

  connect = pkgs.writeShellScript "sessions-tunnel" ''
    person=$1 key=$2
    ${destination}
    # The box's host key is remembered on the first connection, under a name of its own.
    exec ${config.programs.ssh.package}/bin/ssh -N -i "$key" -p "$port" \
      -o BatchMode=yes -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=accept-new \
      -o HostKeyAlias="box-$person" -o ServerAliveInterval=25 -o ServerAliveCountMax=3 \
      -L 127.0.0.1:13773:127.0.0.1:3773 ${forwards} "$person@$endpoint"
  '';
in
{
  options.homelab.sessionsTunnel.forwards = lib.mkOption {
    default = { };
    description = "Further ports of the box to bring to this machine's loopback: the local port, then the box's.";
    type = lib.types.attrsOf lib.types.port;
  };

  options.homelab.sessionsTunnel.via = lib.mkOption {
    default = null;
    description = ''
      Where this machine finds its person's box's SSH, when not on the internet: for one behind a router that already
      carries it, as on a network that lets no SSH out.
    '';
    type = lib.types.nullOr (
      lib.types.submodule {
        options = {
          host = lib.mkOption {
            description = "The address to connect to.";
            type = lib.types.str;
          };
          port = lib.mkOption {
            description = "The port that leads to the box's SSH.";
            type = lib.types.port;
          };
        };
      }
    );
  };

  config.systemd.user.services.sessions-tunnel = {
    # Not after load-login-keys: that one starts after the session, which waits for this one, and systemd breaks the
    # circle by not loading the keys at all. A key that isn't loaded yet is what the restarts are for.
    after = [ "ssh-agent.service" ];
    description = "Tunnel to this person's agent sessions";
    environment.SSH_AUTH_SOCK = "%t/ssh-agent";
    serviceConfig = {
      ExecStart = "${connect} %u ${key}";
      Restart = "on-failure";
      RestartSec = 10;
      # Back off where nothing will change by itself, as with a key that isn't loaded, but not so far that the app
      # stays cut off long after a restarted server is back.
      RestartMaxDelaySec = 30;
      RestartSteps = 5;
    };
    unitConfig.ConditionPathExists = key;
    wantedBy = [ "graphical-session.target" ];
  };
}
