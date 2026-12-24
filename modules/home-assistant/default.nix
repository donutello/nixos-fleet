{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  hostName = config.networking.hostName;
  cfg = config.homelab.home;
  oidcClientId = "home-assistant-${hostName}";
  oidcDiscoveryUrl = "https://login.${fleet.domain}/oauth2/openid/${oidcClientId}/.well-known/openid-configuration";

  commandSwitchType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        commandOff = lib.mkOption {
          type = lib.types.str;
          description = "Shell command that turns the switch off.";
        };
        commandOn = lib.mkOption {
          type = lib.types.str;
          description = "Shell command that turns the switch on.";
        };
        commandState = lib.mkOption {
          default = null;
          type = lib.types.nullOr lib.types.str;
          description = "Optional command whose zero exit status means that the switch is on.";
        };
        commandTimeout = lib.mkOption {
          default = 15;
          type = lib.types.ints.positive;
          description = "Maximum command runtime in seconds.";
        };
        name = lib.mkOption {
          default = name;
          type = lib.types.str;
          description = "The switch's display name.";
        };
        scanInterval = lib.mkOption {
          default = 30;
          type = lib.types.ints.positive;
          description = "Interval between state-command runs in seconds.";
        };
        uniqueId = lib.mkOption {
          default = "home-${hostName}-${name}";
          type = lib.types.str;
          description = "Stable identity used for UI customisation.";
        };
      };
    }
  );

  printerAlertType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        key = lib.mkOption {
          default = "printer:${hostName}:${name}";
          type = lib.types.str;
          description = "Stable deduplication key, shared by the alert's raise and clear actions.";
        };
        message = lib.mkOption {
          type = lib.types.str;
          description = "Complete message to post when a UI automation raises this alert.";
        };
      };
    }
  );

  snmpSensorType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        acceptErrors = lib.mkOption {
          default = false;
          type = lib.types.bool;
          description = "Whether the sensor remains available while its device is unreachable.";
        };
        baseOid = lib.mkOption {
          type = lib.types.str;
          description = "The OID whose value the sensor reads.";
        };
        community = lib.mkOption {
          type = lib.types.str;
          description = ''
            SNMP community, or a `!secret ...` reference. Non-public communities belong in Home Assistant's
            stateful secrets.yaml rather than in the public configuration.
          '';
        };
        defaultValue = lib.mkOption {
          default = null;
          type = lib.types.nullOr lib.types.str;
          description = "Optional value used instead of unknown when acceptErrors is enabled.";
        };
        host = lib.mkOption {
          type = lib.types.str;
          description = "Address of the SNMP device.";
        };
        name = lib.mkOption {
          default = name;
          type = lib.types.str;
          description = "The sensor's display name.";
        };
        port = lib.mkOption {
          default = 161;
          type = lib.types.port;
          description = "UDP port on which the device answers SNMP requests.";
        };
        version = lib.mkOption {
          default = "1";
          type = lib.types.enum [
            "1"
            "2c"
          ];
          description = "Community-based SNMP protocol version.";
        };
      };
    }
  );

  unitSwitchType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        name = lib.mkOption {
          default = name;
          type = lib.types.str;
          description = "The switch's display name.";
        };
        unit = lib.mkOption {
          type = lib.types.str;
          description = "Exact systemd unit that Home Assistant may start, stop and inspect.";
        };
      };
    }
  );

  homePostAlert = pkgs.writeShellApplication {
    name = "home-post-alert";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${../matrix-alerts/post-alert.py} \
        --homeserver ${lib.escapeShellArg fleet.alerts.homeserver} \
        --host-name ${lib.escapeShellArg hostName} \
        --room ${lib.escapeShellArg fleet.alerts.room} \
        --state-dir ${config.services.home-assistant.configDir}/printer-alerts \
        --token-file ${lib.escapeShellArg config.age.secrets.home-alert-bot.path} \
        "$@"
    '';
  };

  systemctl = "${pkgs.systemd}/bin/systemctl";

  commandLineSwitches =
    lib.mapAttrsToList (name: switch: {
      switch = {
        command_off = switch.commandOff;
        command_on = switch.commandOn;
        command_timeout = switch.commandTimeout;
        inherit (switch) name;
        scan_interval = switch.scanInterval;
        unique_id = switch.uniqueId;
      }
      # Home Assistant refuses the whole list over one empty value.
      // lib.optionalAttrs (switch.commandState != null) { command_state = switch.commandState; };
    }) cfg.commandSwitches
    ++ lib.mapAttrsToList (name: switch: {
      switch = {
        command_off = "${systemctl} stop ${lib.escapeShellArg switch.unit}";
        command_on = "${systemctl} start ${lib.escapeShellArg switch.unit}";
        command_state = "${systemctl} is-active --quiet ${lib.escapeShellArg switch.unit}";
        inherit (switch) name;
        unique_id = "home-${hostName}-unit-${name}";
      };
    }) cfg.unitSwitches;

  snmpSensors = lib.mapAttrsToList (_: sensor: {
    accept_errors = sensor.acceptErrors;
    baseoid = sensor.baseOid;
    inherit (sensor) community;
    default_value = sensor.defaultValue;
    inherit (sensor)
      host
      name
      port
      version
      ;
    platform = "snmp";
  }) cfg.snmpSensors;

  communitySecrets = lib.unique (
    map (lib.removePrefix "!secret ") (
      builtins.filter (lib.hasPrefix "!secret ") (
        lib.mapAttrsToList (_: sensor: sensor.community) cfg.snmpSensors
      )
    )
  );

  httpSettings = pkgs.writeText "home-assistant-http.json" (
    builtins.toJSON (
      lib.filterAttrs (_: value: value != null) config.services.home-assistant.config.http
    )
  );

  # It refuses to start when a field is missing, so a new store holds its defaults for those that aren't declared.
  freshHttpStore = pkgs.writeText "home-assistant-fresh-http.json" (
    builtins.toJSON {
      data.stable = {
        cors_allowed_origins = [ "https://cast.home-assistant.io" ];
        ssl_profile = "intermediate_v6";
        use_x_frame_options = true;
      };
      key = "http";
      minor_version = 1;
      version = 3;
    }
  );

  printerAlertCommands = lib.foldl' (commands: item: commands // item) { } (
    lib.mapAttrsToList (name: alert: {
      "printer_alert_${name}" =
        "${homePostAlert}/bin/home-post-alert raise ${lib.escapeShellArg alert.key} ${lib.escapeShellArg alert.message}";
      "printer_alert_clear_${name}" =
        "${homePostAlert}/bin/home-post-alert clear ${lib.escapeShellArg alert.key}";
    }) cfg.printerAlerts
  );

  managedUnits = lib.sort lib.lessThan (
    lib.unique (lib.mapAttrsToList (_: switch: switch.unit) cfg.unitSwitches)
  );
  restartUnits = lib.sort lib.lessThan (lib.unique cfg.restartUnits);

  homeAssistantConfig = {
    # Discovery and signing keys are fetched only during sign-in, so the identity provider is not a startup dependency.
    auth_oidc = {
      client_id = oidcClientId;
      discovery_url = oidcDiscoveryUrl;
      features = {
        automatic_person_creation = true;
        # Matching the short username carries an existing household account's data into its first OIDC sign-in.
        automatic_user_linking = true;
      };
      # Kanidm's plain `groups` scope carries ids instead of names.
      groups_scope = "groups_name";
      id_token_signing_alg = "ES256";
      roles = {
        admin = "${oidcClientId}-admins";
        user = "${oidcClientId}-users";
      };
    };
    default_config = { };
    # nginx alone supplies client addresses; direct access and forwarding headers from other sources are excluded.
    http = {
      ip_ban_enabled = true;
      login_attempts_threshold = 5;
      server_host = [
        "127.0.0.1"
        "::1"
      ];
      server_port = 8123;
      trusted_proxies = [
        "127.0.0.1"
        "::1"
      ];
      use_x_forwarded_for = true;
    };
  }
  // lib.optionalAttrs (commandLineSwitches != [ ]) { command_line = commandLineSwitches; }
  // lib.optionalAttrs (snmpSensors != [ ]) { sensor = snmpSensors; }
  // lib.optionalAttrs (printerAlertCommands != { }) { shell_command = printerAlertCommands; };
in
{
  imports = [ ../restic-backup ];

  options.homelab.home = {
    commandSwitches = lib.mkOption {
      default = { };
      type = lib.types.attrsOf commandSwitchType;
      description = "Command-line switches for devices and commands outside Home Assistant.";
    };
    commandSwitchSecrets = lib.mkOption {
      default = [ ];
      type = lib.types.listOf (lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*");
      description = ''
        Additional secret basenames, without the .age suffix, found in this host's secrets directory and decrypted
        for hass. Command switches use these for action-specific credentials such as a remote devbox restart key.
      '';
    };
    printerAlerts = lib.mkOption {
      default = { };
      type = lib.types.attrsOf printerAlertType;
      description = ''
        Printer faults exposed as shell_command.printer_alert_<name> and
        shell_command.printer_alert_clear_<name>. UI automations raise a fault once and clear its deduplication
        key after recovery; completed prints need no entry here.
      '';
    };
    restartUnits = lib.mkOption {
      default = [ ];
      type = lib.types.listOf lib.types.str;
      description = ''
        Exact systemd units that separately declared command switches may restart. Keeping these separate from
        unitSwitches does not widen the start-and-stop authority of ordinary machine switches.
      '';
    };
    snmpSensors = lib.mkOption {
      default = { };
      type = lib.types.attrsOf snmpSensorType;
      description = "Local printer and device sensors read over community-based SNMP.";
    };
    unitSwitches = lib.mkOption {
      default = { };
      type = lib.types.attrsOf unitSwitchType;
      description = "Systemd units exposed as switches, with start and stop authorised only for the named units.";
    };
  };

  config = {
    age.secrets = {
      # Command switches run as hass and receive only their command-specific credentials.
      guest-wifi-key = {
        file = secrets + "/${hostName}/guest-wifi-key.age";
        group = "hass";
        mode = "0400";
        owner = "hass";
      };
      # A separate decrypted copy and state directory keep printer delivery from widening the root alert sender's access.
      home-alert-bot = {
        file = secrets + "/shared/alert-bot.age";
        group = "hass";
        mode = "0400";
        owner = "hass";
      };
    }
    // lib.listToAttrs (
      map (name: {
        inherit name;
        value = {
          file = secrets + "/${hostName}/${name}.age";
          group = "hass";
          mode = "0400";
          owner = "hass";
        };
      }) cfg.commandSwitchSecrets
    );

    assertions = [
      {
        assertion = builtins.elem hostName fleet.signIn.homeAssistantHosts;
        message = "home-assistant requires this host's OAuth2 client in fleet.signIn.homeAssistantHosts.";
      }
      {
        assertion = (pkgs.home-assistant-custom-components.moonraker.meta.broken or false) == false;
        message = "The packaged Home Assistant Moonraker integration must not be marked broken.";
      }
      {
        assertion = lib.all (name: builtins.match "[a-z0-9]+(_[a-z0-9]+)*" name != null) (
          lib.attrNames cfg.printerAlerts
        );
        message = "homelab.home.printerAlerts names must be lower-case snake_case action suffixes.";
      }
      {
        assertion =
          lib.intersectLists cfg.commandSwitchSecrets [
            "guest-wifi-key"
            "home-alert-bot"
          ] == [ ];
        message = "A Home Assistant command-switch secret cannot replace one of the module's own credentials.";
      }
      {
        assertion =
          lib.intersectLists (lib.attrNames cfg.commandSwitches) (lib.attrNames cfg.unitSwitches) == [ ];
        message = "A Home Assistant command switch and unit switch cannot use the same name.";
      }
    ];

    homelab = {
      backup.folders = [ config.services.home-assistant.configDir ];
      proxy."home-${hostName}" = {
        clientMaxBodySize = "1m";
        extraConfig = "expires $homeAssistantExpires;";
        port = 8123;
      };
    };

    # The password page is dated 1970, so a browser keeps it for years. One that got it while the Kanidm sign-in was away
    # would never ask again.
    services.nginx.appendHttpConfig = ''
      map $uri $homeAssistantExpires {
        default off;
        /auth/authorize epoch;
      }
    '';

    security.polkit = lib.mkIf (managedUnits != [ ] || restartUnits != [ ]) {
      enable = true;
      # Unit-switch queries are unprivileged reads; write verbs are granted separately for each declared authority.
      extraConfig = ''
        polkit.addRule(function(action, subject) {
          var startStopUnits = ${builtins.toJSON managedUnits};
          var restartUnits = ${builtins.toJSON restartUnits};
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              subject.user == "hass") {
            var unit = action.lookup("unit");
            var verb = action.lookup("verb");
            var mayStartStop =
              ["start", "stop"].indexOf(verb) !== -1 &&
              startStopUnits.indexOf(unit) !== -1;
            var mayRestart =
              verb == "restart" && restartUnits.indexOf(unit) !== -1;
            if (mayStartStop || mayRestart) {
              return polkit.Result.YES;
            }
          }
        });
      '';
    };

    services.home-assistant = {
      enable = true;
      config = homeAssistantConfig;
      customComponents = [
        pkgs.home-assistant-custom-components.auth_oidc
        pkgs.home-assistant-custom-components.moonraker
      ];
      # ZHA is configured through the UI, so its dependencies cannot be discovered from the managed YAML.
      extraComponents = [
        "command_line"
        "default_config"
        "shell_command"
        "snmp"
        "zha"
      ];
    };

    systemd.services.home-assistant = {
      path = [ pkgs.openssh ];
      # One name missing from secrets.yaml makes Home Assistant start in recovery mode: no automations and no Kanidm.
      preStart =
        lib.concatMapStrings (name: ''
          secretsFile=${config.services.home-assistant.configDir}/secrets.yaml
          if ! grep -qs ${lib.escapeShellArg "^${name}:"} "$secretsFile"; then
            (umask 077; printf '\n%s: "%s"\n' ${lib.escapeShellArg name} "$(${pkgs.openssl}/bin/openssl rand -hex 12)" >> "$secretsFile")
            echo "secrets.yaml had no ${name}: a random value was made, and its device needs the same one"
          fi
        '') communitySecrets
        # Home Assistant reads `http` from its own storage: it copies the YAML there once, as a trial that it drops after
        # five minutes unless somebody confirms it in the browser, and ignores the YAML from then on.
        + ''
          httpStore=${config.services.home-assistant.configDir}/.storage/http
          mkdir -p "$(dirname "$httpStore")"
          [ -s "$httpStore" ] || cp --no-preserve=mode ${freshHttpStore} "$httpStore"
          ${lib.getExe pkgs.jq} --slurpfile declared ${httpSettings} '
            .data.stable += $declared[0] + {created_at: (now | todate), error: null, error_message: null}
            | .data.pending = null
            | .data.yaml_migration_done = true
          ' "$httpStore" > "$httpStore.new"
          mv "$httpStore.new" "$httpStore"
        '';
    };
  };
}
