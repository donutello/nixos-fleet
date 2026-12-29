{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.designModels;
  localApiBase = "http://127.0.0.1:17252${cfg.apiPath}";

  scheduler = pkgs.writers.writePython3Bin "design-models-scheduler" { } ''
    import subprocess
    import time
    from datetime import datetime, time as wall_time, timedelta
    from zoneinfo import ZoneInfo

    OFFICE_ZONE = ZoneInfo("${config.time.timeZone}")
    UNIT = "design-models-upstream.service"


    def available(now: datetime) -> bool:
        if now.weekday() >= 5:
            return True
        minute = now.hour * 60 + now.minute
        return minute < 7 * 60 or minute >= 19 * 60


    def next_boundary(now: datetime) -> datetime:
        for day_offset in range(3):
            day = now.date() + timedelta(days=day_offset)
            for hour in (7, 19):
                boundary = datetime.combine(
                    day, wall_time(hour=hour), OFFICE_ZONE
                )
                if boundary > now:
                    return boundary
        raise AssertionError("no availability boundary found")


    def reconcile(active: bool) -> None:
        result = subprocess.run(
            ["systemctl", "is-active", "--quiet", UNIT], check=False
        )
        if (result.returncode == 0) == active:
            return
        action = "start" if active else "stop"
        subprocess.run(["systemctl", action, UNIT], check=True)


    while True:
        desired = available(datetime.now(OFFICE_ZONE))
        reconcile(desired)

        now = datetime.now(OFFICE_ZONE)
        if available(now) != desired:
            continue
        delay = (next_boundary(now) - now).total_seconds()
        time.sleep(min(60.0, max(0.1, delay)))
  '';
in
{
  imports = [ ../litellm-gateway ];

  options.homelab.designModels = {
    apiPath = lib.mkOption {
      description = "The office listener's OpenAI-compatible API base path, including its /v1 suffix where used, without a trailing slash.";
      type = lib.types.strMatching "/.*";
    };

    designModel = lib.mkOption {
      description = "The exact model identifier the office listener expects for design generation.";
      type = lib.types.strMatching ".+";
    };

    layerModel = lib.mkOption {
      description = "The exact model identifier the office listener expects for layer splitting.";
      type = lib.types.strMatching ".+";
    };

    officeAddress = lib.mkOption {
      description = "The VPN-reachable address on which the office model listener accepts connections at port 17252.";
      type = lib.types.strMatching ".+";
    };
  };

  config = {
    assertions = [
      {
        assertion = config.time.timeZone != null;
        message = "design-models needs time.timeZone to evaluate the office lending window.";
      }
    ];

    # Keeping the routes registered isolates an unavailable office deployment to its own callers.
    homelab.aiGateway.models = {
      design = {
        apiBase = localApiBase;
        mode = "image_generation";
        model = cfg.designModel;
      };
      layer-splitting = {
        apiBase = localApiBase;
        mode = "image_generation";
        model = cfg.layerModel;
      };
    };

    systemd.services = {
      design-models-scheduler = {
        after = [ "time-sync.target" ];
        description = "Open and close the office design-model upstream path";
        path = [ pkgs.systemd ];
        serviceConfig = {
          Environment = [ "TZDIR=${pkgs.tzdata}/share/zoneinfo" ];
          ExecStart = "${scheduler}/bin/design-models-scheduler";
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          Restart = "always";
          RestartSec = "1s";
          RestrictAddressFamilies = [ "AF_UNIX" ];
          Type = "simple";
        };
        wantedBy = [ "multi-user.target" ];
        wants = [ "time-sync.target" ];
      };

      design-models-upstream = {
        description = "Forward gateway design-model requests over the office VPN path";
        serviceConfig = {
          AmbientCapabilities = "";
          CapabilityBoundingSet = "";
          DynamicUser = true;
          ExecStart = "${lib.getExe pkgs.socat} TCP4-LISTEN:17252,bind=127.0.0.1,reuseaddr,fork TCP4:${cfg.officeAddress}:17252";
          # socat leaves with this when it is stopped, as it is after lending hours: not a failure.
          SuccessExitStatus = 143;
          # Closing the whole forwarding cgroup also disconnects accepted requests at the end of lending hours.
          KillMode = "control-group";
          NoNewPrivileges = true;
          PrivateDevices = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          Restart = "always";
          RestartSec = "1s";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_UNIX"
          ];
          TimeoutStopSec = "5s";
        };
      };
    };
  };
}
