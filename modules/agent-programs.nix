{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  claudeCodeOutputStyles = lib.mapAttrs (
    _: person: person.claudeCodeOutputStyle or null
  ) fleet.people;
  claudeCodeOutputStylesFile = pkgs.writeText "claude-code-output-styles.json" (
    builtins.toJSON claudeCodeOutputStyles
  );
  writeClaudeCodeOutputStyle = pkgs.writeShellApplication {
    name = "write-claude-code-output-style";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      user=$1
      home=$2

      if ! jq -e --arg user "$user" 'has($user)' ${claudeCodeOutputStylesFile} >/dev/null; then
        exit 0
      fi

      style=$(jq -r --arg user "$user" '.[$user] // empty' ${claudeCodeOutputStylesFile})
      directory="$home/.claude"
      settings="$directory/settings.json"

      if [ ! -e "$settings" ] && [ -z "$style" ]; then
        exit 0
      fi

      current='{}'
      if [ -e "$settings" ]; then
        current=$(cat "$settings")
      fi

      updated=$(jq --arg style "$style" '
        if type != "object" then
          error("settings must contain a JSON object")
        elif $style == "" then
          del(.outputStyle)
        else
          .outputStyle = $style
        end
      ' <<<"$current")

      mkdir -p "$directory"
      temporary=$(mktemp "$directory/.settings.json.XXXXXX")
      trap 'rm -f "$temporary"' EXIT
      printf '%s\n' "$updated" >"$temporary"
      mv "$temporary" "$settings"
      trap - EXIT
    '';
  };
in
{
  options.homelab.opencodeSettings = lib.mkOption {
    default = { };
    description = "What opencode's managed configuration holds besides what it denies, such as its models.";
    type = lib.types.attrs;
  };

  config = {
    environment = {
      etc = {
        # Managed settings outrank user and project files, so a session cannot restore subagents or
        # re-enable reporting and self-installation.
        "claude-code/managed-settings.json".text = builtins.toJSON {
          env = {
            # Each thing by name: CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC also stops the account's limits being read.
            DISABLE_ERROR_REPORTING = "1";
            DISABLE_FEEDBACK_COMMAND = "1";
            DISABLE_TELEMETRY = "1";
            CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL = "1";
            DISABLE_UPDATES = "1";
          };
          permissions.deny = [
            "Agent"
            "Task"
          ];
        };

        # Update checks, analytics, feedback submission and metrics are separate switches; disabling one
        # leaves the others active.
        "codex/config.toml".text = ''
          check_for_update_on_startup = false

          [analytics]
          enabled = false

          [feedback]
          enabled = false

          [otel]
          metrics_exporter = "none"
        '';

        # Requirements constrain user and project configuration; ordinary system defaults would let a
        # session restore built-in subagents and bypass the shared queue. Both flags are needed because
        # the newer flag can restore subagents even when the older one is disabled.
        "codex/requirements.toml".text = ''
          [features]
          multi_agent = false
          multi_agent_v2 = false
        '';

        # Denials remove the subagent tool and refuse external paths; policies also hard-deny both after
        # user, project and agent rules, so a later allow cannot reopen them.
        # Keep this as tool policy, not a security boundary: shell paths are inferred from command text.
        "opencode/opencode.json".text = builtins.toJSON (
          {
            permissions = [
              {
                action = "external_directory";
                effect = "deny";
                resource = "*";
              }
              {
                action = "subagent";
                effect = "deny";
                resource = "*";
              }
            ];
            policies = [
              {
                action = "tool.use";
                effect = "deny";
                resource = "external_directory:*";
              }
              {
                action = "tool.use";
                effect = "deny";
                resource = "subagent:*";
              }
            ];
          }
          // config.homelab.opencodeSettings
        );
      };

      sessionVariables = {
        OPENCODE_DISABLE_AUTOUPDATE = "true";

        # The catalogue poll is independent of the updater and would otherwise continue at runtime.
        OPENCODE_DISABLE_MODELS_FETCH = "true";
      };

      systemPackages = pkgs.homelab.agents;
    };

    # Claude Code and the skill set it ships are the only unfree agent packages; a list merges with the other
    # unfree exceptions.
    nixpkgs.config.allowUnfreePackages = [
      "anthropic-skills"
      "claude-code"
    ];

    # Output style is personal taste, so only that key is managed in the person's own file; all other
    # settings stay theirs. An absent or null fleet value removes the key and selects the default style.
    systemd.user.services.claude-code-output-style = {
      description = "Set the personal Claude Code output style";
      serviceConfig = {
        ExecStart = "${lib.getExe writeClaudeCodeOutputStyle} %u %h";
        Type = "oneshot";
      };
      wantedBy = [ "default.target" ];
    };
  };
}
