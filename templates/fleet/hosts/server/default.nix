{
  fleet,
  modules,
  ...
}:

{
  imports = [
    modules.server

    modules.agent-programs
    modules.bcachefs-tpm-unlock
    modules.devbox-abroad-proxy
    modules.devbox-sites-login
    modules.mcp-drive-browser
    modules.mcp-file-ticket
    modules.mcp-find-passages
    modules.mcp-look-at-pictures
    modules.mcp-look-at-servers
    modules.mcp-look-at-video
    modules.mcp-look-up-nixos
    modules.mcp-make-pictures
    modules.mcp-search-code
    modules.mcp-search-past-sessions
    modules.mcp-search-web
    modules.mcp-transcribe-recordings
    modules.mcp-use-vikunja

    ./agents.nix
    ./code.nix
    ./comms.nix
    ./data.nix
    ./games.nix
    ./hardware.nix
  ];

  disko.devices.disk.main.content.partitions.swap.content.randomEncryption = true;

  homelab = {
    devbox.abroadProxy = {
      address = "10.0.0.2/32";
      privateKeyFile = "/run/agenix/abroad-proxy-key";
      resolver = "10.0.0.1";
      server = "192.0.2.1";
      serverPort = 51820;
      serverPublicKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
    };

    agentBrowser = {
      cdpUrl = "http://127.0.0.1:9222";
      pageUrl = "https://browser.${fleet.agentSites.domain}/vnc.html";
    };

    vikunja.mcpEndpoint = "https://plans.${fleet.domain}/api/v2/mcp";

    webSearch.noticeCommand = "/run/current-system/sw/bin/agent-web-notice";
  };

  networking = {
    useDHCP = false;
    useNetworkd = true;
  };

  nixpkgs.config.allowUnfree = true;

  system.stateVersion = "26.11";

  systemd.network = {
    links."10-lan" = {
      linkConfig.Name = "lan0";
      matchConfig.MACAddress = fleet.sites.home.addresses.server.mac;
    };

    networks."10-lan" = {
      linkConfig.RequiredForOnline = "routable";
      matchConfig.Name = "lan0";
      networkConfig = {
        DHCP = "ipv4";
        IPv6AcceptRA = true;
      };
    };
  };

  users = {
    groups.sam = { };

    users = {
      nginx.extraGroups = [ "stalwart" ];

      sam = {
        group = "sam";
        isNormalUser = true;
      };
    };
  };
}
