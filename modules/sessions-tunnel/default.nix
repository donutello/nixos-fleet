# Keeps a workstation's t3code app connected to its person's box from anywhere, without a VPN.
{
  fleet,
  lib,
  pkgs,
  ...
}:

let
  login = "%h/.config/sessions-tunnel/login";

  connect = pkgs.writeShellScript "sessions-tunnel" ''
    AUTH=$(< "$1")
    export AUTH
    exec ${lib.getExe' pkgs.chisel "chisel"} client --keepalive 25s --max-retry-interval 30s \
      "https://tunnel-$2.${fleet.domain}" 127.0.0.1:13773:localhost:3773
  '';
in
{
  systemd.user = {
    # The box's `sessions-connect laptop` writes the login file: until then there is nothing to run.
    paths.sessions-tunnel = {
      pathConfig.PathExists = login;
      wantedBy = [ "default.target" ];
    };

    services.sessions-tunnel = {
      description = "Tunnel to this person's agent sessions";
      serviceConfig = {
        ExecStart = "${connect} ${login} %u";
        Restart = "always";
        RestartSec = 10;
      };
      unitConfig.ConditionPathExists = login;
    };
  };
}
