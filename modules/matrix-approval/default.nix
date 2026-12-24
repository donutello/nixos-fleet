{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.approval;
  groupName = "approval";
  socketPath = "/run/approval/request.sock";
  statePath = "/var/lib/approval/state.json";
  inherit (lib) mkOption types;

  channelType = types.submodule {
    options = {
      approver = mkOption {
        type = types.str;
        description = "Matrix user ID whose own reaction decides requests sent to this room.";
      };
      secret = mkOption {
        type = types.str;
        description = "Host secret containing the room bot's homeserver, token and room assignments.";
      };
    };
  };

  argumentType = types.submodule {
    options = {
      name = mkOption {
        type = types.strMatching "[a-z][A-Za-z0-9]*";
        description = "Argument name used by a whole {name} item in the command's argument vector.";
      };
      pattern = mkOption {
        type = types.str;
        default = ".+";
        description = "Python regular expression that the complete argument must match.";
      };
    };
  };

  commandType = types.submodule {
    options = {
      arguments = mkOption {
        type = types.listOf argumentType;
        default = [ ];
        description = "Ordered arguments accepted from a requester and substituted into argv.";
      };
      argv = mkOption {
        type = types.listOf types.str;
        description = "Argument vector executed without a shell, with declared arguments inserted as whole items.";
      };
      channel = mkOption {
        type = types.str;
        description = "Approval channel that decides this command.";
      };
      description = mkOption {
        type = types.str;
        description = "Plain-language action shown with the approval request.";
      };
      unattended = mkOption {
        type = types.attrsOf types.bool;
        default = { };
        description = "Per-box permission to run without asking. An omitted box is always off.";
      };
    };
  };

  requesterType = types.submodule {
    options = {
      box = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Box name matched by unattended allowances, or null for a caller that is not a box.";
      };
      channel = mkOption {
        type = types.str;
        description = "Approval channel whose commands this operating-system user may request.";
      };
    };
  };

  commandNames = lib.attrNames cfg.commands;
  requesterBoxes = lib.unique (
    lib.concatMap (requester: lib.optional (requester.box != null) requester.box) (
      lib.attrValues cfg.requesters
    )
  );
  secretNames = lib.unique (map (channel: channel.secret) (lib.attrValues cfg.channels));

  validCommandName =
    name:
    let
      parts = lib.splitString "/" name;
    in
    if builtins.length parts != 2 then
      false
    else
      builtins.head parts == config.homelab.inventoryName
      && builtins.match "[a-z0-9]+(-[a-z0-9]+)*" (lib.elemAt parts 1) != null;

  commandPlaceholders =
    command:
    map (token: builtins.substring 1 (builtins.stringLength token - 2) token) (
      lib.filter (
        token: builtins.stringLength token >= 3 && lib.hasPrefix "{" token && lib.hasSuffix "}" token
      ) command.argv
    );

  validCommandSchema =
    name:
    let
      command = cfg.commands.${name};
      argumentNames = map (argument: argument.name) command.arguments;
      placeholders = commandPlaceholders command;
      sort = lib.sort (a: b: a < b);
    in
    command.argv != [ ]
    && builtins.length argumentNames == builtins.length (lib.unique argumentNames)
    && sort argumentNames == sort placeholders;

  invalidCommandNames = lib.filter (name: !validCommandName name) commandNames;
  invalidCommandChannels = lib.filter (
    name: !builtins.hasAttr cfg.commands.${name}.channel cfg.channels
  ) commandNames;
  invalidCommandSchemas = lib.filter (name: !validCommandSchema name) commandNames;
  invalidRequesterChannels = lib.filter (
    name: !builtins.hasAttr cfg.requesters.${name}.channel cfg.channels
  ) (lib.attrNames cfg.requesters);
  invalidUnattendedBoxes = lib.concatMap (
    name:
    map (box: "${name}: ${box}") (
      lib.filter (box: !lib.elem box requesterBoxes) (lib.attrNames cfg.commands.${name}.unattended)
    )
  ) commandNames;

  runtimeConfig = pkgs.writeText "approval-config.json" (
    builtins.toJSON {
      channels = lib.mapAttrs (_: channel: {
        inherit (channel) approver;
        homeserver = fleet.alerts.homeserver;
        secretPath = config.age.secrets.${channel.secret}.path;
      }) cfg.channels;
      commands = lib.mapAttrs (_: command: {
        inherit (command)
          arguments
          argv
          channel
          description
          unattended
          ;
      }) cfg.commands;
      requesters = lib.mapAttrs (_: requester: {
        inherit (requester) box channel;
      }) cfg.requesters;
      socket = socketPath;
      socketGroup = groupName;
      state = statePath;
    }
  );

  approvalRequest = pkgs.writeShellApplication {
    name = "approval-request";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${./approval.py} client --socket ${socketPath} "$@"
    '';
  };
in
{
  options.homelab.approval = {
    channels = mkOption {
      type = types.attrsOf channelType;
      default = { };
      description = "Matrix rooms and the one person whose reactions decide requests in each room.";
    };
    commands = mkOption {
      type = types.attrsOf commandType;
      default = { };
      description = "Named commands keyed as <host>/<verb>, registered by the modules that own their actions.";
    };
    requesters = mkOption {
      type = types.attrsOf requesterType;
      default = { };
      description = "Operating-system users authenticated by the request socket and mapped to a channel and box.";
    };
  };

  config = {
    # Requesters reach the socket, while only the service can read the room credentials.
    age.secrets = lib.listToAttrs (
      map (secret: {
        name = secret;
        value = {
          file = secrets + "/${config.homelab.inventoryName}/${secret}.age";
          group = "root";
          mode = "0400";
          owner = "root";
        };
      }) secretNames
    );

    assertions = [
      {
        assertion = invalidCommandNames == [ ];
        message = "Approval commands must be named <this-host>/<kebab-case-verb>: ${lib.concatStringsSep ", " invalidCommandNames}";
      }
      {
        assertion = invalidCommandChannels == [ ];
        message = "Approval commands name an unknown channel: ${lib.concatStringsSep ", " invalidCommandChannels}";
      }
      {
        assertion = invalidCommandSchemas == [ ];
        message = "Approval command arguments and argv placeholders disagree: ${lib.concatStringsSep ", " invalidCommandSchemas}";
      }
      {
        assertion = invalidRequesterChannels == [ ];
        message = "Approval requesters name an unknown channel: ${lib.concatStringsSep ", " invalidRequesterChannels}";
      }
      {
        assertion = invalidUnattendedBoxes == [ ];
        message = "Approval unattended allowances name no requester's box: ${lib.concatStringsSep ", " invalidUnattendedBoxes}";
      }
    ];

    environment.systemPackages = [ approvalRequest ];

    systemd.services.approval = {
      description = "Matrix-approved named commands";
      serviceConfig = {
        ExecStart = "${pkgs.python3}/bin/python3 ${./approval.py} serve ${runtimeConfig}";
        Group = groupName;
        Restart = "on-failure";
        RuntimeDirectory = "approval";
        # A default: where the devbox is imported, its people connect to the socket, which authenticates them by
        # peer credentials, so the directory is opened to them there.
        RuntimeDirectoryMode = lib.mkDefault "0750";
        # A running box holds on to the directory it started with, so a new one would cut it off until its next restart.
        RuntimeDirectoryPreserve = "yes";
        StateDirectory = "approval";
        StateDirectoryMode = "0700";
        User = "root";
        WorkingDirectory = "/var/lib/approval";
      };
      wantedBy = [ "multi-user.target" ];
    };

    users.groups.${groupName}.members = lib.attrNames cfg.requesters;
  };
}
