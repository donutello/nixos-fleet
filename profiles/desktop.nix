{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  physicalMachine = !config.boot.isContainer;
  hardwareReport = config.hardware.facter.report;
  bluetoothDetected = config.hardware.facter.detected.bluetooth.enable;
  hostAdmins = fleet.hostAdmins.${config.networking.hostName} or [ ];
in
{
  imports = [ ./base.nix ];

  environment = {
    # Prefer the graphical prompt without taking passphrase input away from terminal-only sessions.
    sessionVariables.SSH_ASKPASS_REQUIRE = "prefer";

    systemPackages = with pkgs; [
      ffmpeg
      mpv
      obs-studio
      qbittorrent
    ];

    # uv-installed Pythons look for /etc/ssl/cert.pem, which NixOS does not provide.
    # Before removing this, clear SSL_CERT_FILE and run that interpreter with
    # `python -c 'import urllib.request; urllib.request.urlopen("https://example.com")'`;
    # it currently fails with CERTIFICATE_VERIFY_FAILED and must succeed first.
    variables.SSL_CERT_FILE = config.security.pki.caBundle;
  };

  # A reportless bare-metal machine can still have a radio, while a container uses its host's.
  # Without an adapter BlueZ remains D-Bus-activated and unused.
  hardware = {
    bluetooth.enable = physicalMachine && (hardwareReport == { } || bluetoothDetected);
    # The hardware report would start a second DHCP client on every card NetworkManager already runs.
    facter.detected.dhcp.enable = false;
  };

  networking.networkmanager = {
    # Containers receive networking from their host; bare-metal desktops also need Wi-Fi management.
    enable = physicalMachine;
    # Network state must not depend on periodic requests to an external connectivity service.
    settings.main."connectivity.enabled" = false;
  };

  programs = {
    brave = {
      enable = true;
      # Brave's two reporting channels are separate from Chromium's metrics switch.
      policies = {
        BraveP3AEnabled = false;
        BraveStatsPingEnabled = 0;
        MetricsReportingEnabled = false;
      };
    };

    nix-ld.enable = true;

    ssh = {
      askPassword = "${pkgs.kdePackages.ksshaskpass}/bin/ksshaskpass";
      enableAskPassword = true;
      startAgent = true;
    };
  };

  # PipeWire can request realtime scheduling through rtkit; Plasma does not enable that bridge itself.
  security.rtkit.enable = true;

  services = {
    # The login keys load into OpenSSH's agent, whose place GCR's would take on COSMIC and GNOME.
    gnome.gcr-ssh-agent.enable = false;

    # Only bare-metal machines own firmware; a container must not inspect or flash its host's devices.
    fwupd.enable = physicalMachine;

    pipewire = {
      enable = true;
      alsa = {
        enable = true;
        support32Bit = true;
      };
      pulse.enable = true;
    };

    printing = {
      enable = true;
      # Queues come from the declared printer list, so remote queue discovery would only add network chatter.
      browsed.enable = false;
    };
  };

  # A desktop's configuration changes only when its owner chooses to update it.
  system.autoUpgrade.enable = false;

  users.users = lib.mkIf physicalMachine (
    lib.genAttrs hostAdmins (_: {
      extraGroups = [ "networkmanager" ];
    })
  );
}
