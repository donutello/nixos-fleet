{
  config,
  fleet,
  lib,
  options,
  pkgs,
  ...
}:

let
  # Agent credentials are separate from administrative keys; a person without a published agent key gets no login.
  agentPeople = lib.filterAttrs (_: person: person ? agentsKey) fleet.people;
  agentNames = lib.mapAttrsToList (person: _: "${person}-agents") agentPeople;
  hardwarePath = "/run/agent-readonly-ssh/hardware";

  hardwareCollector = pkgs.writeShellApplication {
    name = "agent-readonly-hardware";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnused
      pkgs.pciutils
      pkgs.smartmontools
    ];
    text = ''
      temporary=$(mktemp "${hardwarePath}.XXXXXX")
      trap 'rm -f "$temporary"' EXIT

      {
        printf '%s\n' 'Display devices:'
        lspci -nn | sed -n -E '/VGA compatible controller|3D controller|Display controller/p'

        # The host's driver module supplies the diagnostic tool matching its loaded kernel driver.
        if [ -x /run/current-system/sw/bin/nvidia-smi ]; then
          printf '\n%s\n' 'NVIDIA state:'
          /run/current-system/sw/bin/nvidia-smi || true
        fi

        printf '\n%s\n' 'Disk health:'
        while read -r -a device; do
          if [ "''${#device[@]}" -gt 0 ]; then
            smartctl --nocheck=standby --all "''${device[@]}" || true
          fi
        done < <(smartctl --scan | sed 's/[[:space:]]*#.*$//')
      } >"$temporary"

      chmod 0644 "$temporary"
      mv "$temporary" ${hardwarePath}
      trap - EXIT
    '';
  };

  # Store paths make some lines longer than the linter allows, and naming one exception drops its default ones (W503).
  readonlyShell =
    pkgs.writers.writePython3Bin "agent-readonly-shell"
      {
        flakeIgnore = [
          "E501"
          "W503"
        ];
      }
      ''
        import os
        import re
        import shlex
        import subprocess
        import sys

        APPROVAL = "/run/current-system/sw/bin/approval-request"
        # Any program may run in here, since nothing can be written and nothing reached. The Nix daemon would build
        # for it, and the login's own service manager would start programs outside.
        LOOK_ONLY = [
            "${pkgs.coreutils}/bin/timeout",
            "--kill-after=5",
            "600",
            "${pkgs.bubblewrap}/bin/bwrap",
            "--unshare-user",
            "--unshare-ipc",
            "--unshare-uts",
            "--unshare-net",
            "--die-with-parent",
            "--new-session",
            "--ro-bind",
            "/",
            "/",
            "--dev",
            "/dev",
            "--size",
            "268435456",
            "--tmpfs",
            "/tmp",
            "--tmpfs",
            "/nix/var/nix/daemon-socket",
            "--tmpfs",
            "/run/user",
            "--chdir",
            "/",
            "--setenv",
            "PATH",
            "/run/current-system/sw/bin",
            "--",
            "${pkgs.runtimeShell}",
            "-c",
        ]
        HARDWARE = "${hardwarePath}"
        JOURNALCTL = "${pkgs.systemd}/bin/journalctl"
        SS = "${pkgs.iproute2}/bin/ss"
        SYSTEMCTL = "${pkgs.systemd}/bin/systemctl"

        UNIT = re.compile(
            r"[A-Za-z0-9:_.@-]+\."
            r"(service|socket|target|timer|mount|automount|path|slice|scope|device|swap)"
        )
        NAME = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*")
        REQUEST_ID = re.compile(r"[0-9a-f]{8}")

        USAGE = """Read-only commands:
          logs [UNIT]       Show the latest 200 system or unit journal entries.
          units             List loaded system units and their state.
          unit UNIT         Show one unit's status.
          ports             List listening TCP and UDP sockets.
          hardware          Show display-device, NVIDIA and disk-health state.
          run LINE          Run a shell line that can neither write nor use the network.
          request HOST VERB [ARGUMENT ...]
                            Submit a registered command for Matrix approval.
          wait REQUEST_ID   Wait for an existing approval request's result.
          help              Show this command list."""


        def refuse(message):
            print(message, file=sys.stderr)
            return 64


        def run(arguments):
            return subprocess.call(arguments)


        def approval(arguments):
            if not os.access(APPROVAL, os.X_OK):
                return refuse("Approval requests are unavailable on this host.")
            return run([APPROVAL, *arguments])


        def main():
            if len(sys.argv) != 3 or sys.argv[1] != "-c":
                return refuse("An interactive or unrestricted shell is not available.")

            command = sys.argv[2]
            # ForceCommand reaches this program through the login shell a second time.
            # Internal SFTP therefore meets the same allowlist instead of bypassing it.
            if os.path.realpath(command) == os.path.realpath(sys.argv[0]):
                command = os.environ.get("SSH_ORIGINAL_COMMAND", "")

            # The line is the shell's own to split, so it is taken as it came.
            if command.startswith("run ") and command[4:].strip():
                return run([*LOOK_ONLY, command[4:]])

            try:
                words = shlex.split(command)
            except ValueError as error:
                return refuse(f"Invalid command quoting: {error}")

            if not words:
                return refuse(USAGE)

            if words == ["help"]:
                print(USAGE)
                return 0

            if words == ["logs"]:
                return run([JOURNALCTL, "--system", "--no-pager", "--lines=200"])

            if len(words) == 2 and words[0] == "logs" and UNIT.fullmatch(words[1]):
                return run(
                    [
                        JOURNALCTL,
                        "--system",
                        "--no-pager",
                        "--lines=200",
                        "--unit",
                        words[1],
                    ]
                )

            if words == ["units"]:
                return run(
                    [SYSTEMCTL, "--system", "--no-pager", "--plain", "list-units", "--all"]
                )

            if len(words) == 2 and words[0] == "unit" and UNIT.fullmatch(words[1]):
                return run(
                    [SYSTEMCTL, "--system", "--no-pager", "--full", "status", "--", words[1]]
                )

            if words == ["ports"]:
                return run([SS, "--listening", "--numeric", "--tcp", "--udp"])

            if words == ["hardware"]:
                try:
                    with open(HARDWARE, encoding="utf-8") as state:
                        sys.stdout.write(state.read())
                    return 0
                except OSError as error:
                    return refuse(f"Hardware state is not available yet: {error}")

            if (
                len(words) >= 3
                and words[0] == "request"
                and NAME.fullmatch(words[1])
                and NAME.fullmatch(words[2])
            ):
                return approval(words[1:])

            if (
                len(words) == 2
                and words[0] == "wait"
                and REQUEST_ID.fullmatch(words[1])
            ):
                return approval(["--wait", words[1]])

            return refuse("Only the documented read-only and approval commands are accepted.")


        if __name__ == "__main__":
            sys.exit(main())
      '';

  hasApproval = options.homelab ? approval;
  approvalChannels = if hasApproval then config.homelab.approval.channels else { };
  approvalPeople = lib.filterAttrs (person: _: builtins.hasAttr person approvalChannels) agentPeople;
  rootPeople = lib.filterAttrs (person: _: lib.elem person fleet.admins) approvalPeople;

  # A unit of its own, because the line may restart the approval service that started it, as a switch does.
  runAsRoot = pkgs.writeShellApplication {
    name = "agent-run-as-root";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      unit="approved-$(date +%s)-$$.service"
      status=0
      systemd-run --quiet --wait --collect --expand-environment=no --service-type=exec --unit="$unit" \
        --property=LogRateLimitIntervalSec=0 --setenv=HOME=/root \
        --setenv=PATH=/run/wrappers/bin:/run/current-system/sw/bin \
        -- ${pkgs.runtimeShell} -c "$1" || status=$?
      journalctl --sync
      journalctl --quiet --no-pager --output=cat "_SYSTEMD_UNIT=$unit"
      exit "$status"
    '';
  };
in
{
  config = lib.mkIf (agentNames != [ ]) (
    lib.mkMerge [
      {
        services.openssh.extraConfig = ''
          Match User ${lib.concatStringsSep "," agentNames}
              DisableForwarding yes
              ForceCommand ${readonlyShell}/bin/agent-readonly-shell
              PermitTTY no
              PermitTunnel no
              PermitUserRC no
        '';

        # Disk health requires privileged device access; agents receive only this root collector's text output.
        systemd = {
          services.agent-readonly-hardware = {
            description = "Publish hardware state for read-only agent logins";
            serviceConfig = {
              ExecStart = "${hardwareCollector}/bin/agent-readonly-hardware";
              PrivateTmp = true;
              ProtectHome = true;
              RuntimeDirectory = "agent-readonly-ssh";
              RuntimeDirectoryMode = "0755";
              # The unit ends as soon as the file is written.
              RuntimeDirectoryPreserve = true;
              Type = "oneshot";
            };
            wantedBy = [ "multi-user.target" ];
          };
          timers.agent-readonly-hardware = {
            timerConfig.OnUnitActiveSec = "1min";
            wantedBy = [ "timers.target" ];
          };
        };

        users.users = lib.mapAttrs' (
          person: values:
          lib.nameValuePair "${person}-agents" {
            createHome = false;
            description = "Read-only server access for ${person}'s agents";
            extraGroups = [ "systemd-journal" ];
            home = "/var/empty";
            isNormalUser = true;
            openssh.authorizedKeys.keys = [ values.agentsKey ];
            shell = "${readonlyShell}/bin/agent-readonly-shell";
          }
        ) agentPeople;
      }
      (lib.optionalAttrs hasApproval {
        homelab.approval = {
          commands = lib.mapAttrs' (
            person: _:
            lib.nameValuePair "${config.homelab.inventoryName}/run-as-root-${person}" {
              arguments = [
                {
                  name = "line";
                  # The approver decides by what they see, so characters that hide or reorder text are refused.
                  pattern = ''[^\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]+'';
                }
              ];
              argv = [
                "${runAsRoot}/bin/agent-run-as-root"
                "{line}"
              ];
              channel = person;
              description = "Run this shell line as root on ${config.homelab.inventoryName}";
            }
          ) rootPeople;
          requesters = lib.mapAttrs' (
            person: _:
            lib.nameValuePair "${person}-agents" {
              box = null;
              channel = person;
            }
          ) approvalPeople;
        };
      })
    ]
  );
}
