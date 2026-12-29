{
  config,
  fleet,
  modules,
  ...
}:

let
  agentBoxModule =
    { devbox, pkgs, ... }:
    let
      # Captcha recovery has no agent session to opt in, so it uses the host-held notice credential
      # rather than the session ping command.
      noticeCommand = pkgs.writeShellApplication {
        name = "agent-web-notice";
        runtimeInputs = [ pkgs.python3 ];
        text = ''
          exec python3 ${modules.agent-pings}/ping.py --config /etc/agent-pings/config.json notice "$1"
        '';
      };
    in
    {
      imports = [
        modules.mcp-drive-browser
        modules.mcp-file-ticket
        modules.mcp-find-passages
        modules.mcp-look-at-pictures
        modules.mcp-look-at-servers
        modules.mcp-look-at-video
        modules.mcp-look-up-nixos
        modules.mcp-make-pictures
        modules.mcp-search-code
        modules.mcp-search-web
        modules.mcp-transcribe-recordings
        modules.mcp-use-vikunja
      ];

      environment.systemPackages = [ noticeCommand ];

      homelab = {
        # The way through the site's router may not lead back in, so a box reaches its own host over their link.
        agentServers.server.address = devbox.hostAddress;
        vikunja.mcpEndpoint = "https://plans.${fleet.domain}/api/v2/mcp";
        webSearch.noticeCommand = "${noticeCommand}/bin/agent-web-notice";
      };
    };
in
{
  imports = [
    modules.agent-pings
    modules.agent-rules
    modules.agent-runtime
    modules.agentq
    modules.boxq
    modules.claude-mem
    modules.delegate
    modules.devbox
    modules.devbox-forge-tools
    modules.devbox-sites
    modules.litellm-gateway
    modules.llama-swap-models
    modules.matrix-alerts
    modules.matrix-approval
    modules.mcp-use-nextcloud
    modules.mcp-use-trilium
    modules.speech-to-text
  ];

  config = {
    homelab = {
      agentSites = {
        collaboratorTokens = {
          forgejo = config.age.secrets.site-forgejo-token.path;
          github = config.age.secrets.site-github-token.path;
        };
        externalInterface = "lan0";
        hostAddress = "10.220.0.1";
        imageLimits = {
          cpus = "2";
          memory = "2G";
        };
        localAddress = "10.220.0.2";
        pushKeys = {
          alex = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIP0WzHh1SCStI5zD9yGdQ+lo/RD3LXeG3qaXuqSVKmq9";
          sam = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKmZbmUbUIdqD8P9JmK9ZB1cYlroNdNXXgCBX8Lps6a5";
        };
        subordinateRange = {
          size = 4096;
          start = 1024;
        };
      };

      devbox = {
        boxes = {
          alex = {
            address = "10.210.0.2";
            hostAddress = "10.210.0.1";
            memoryMax = "4G";
            sshPort = fleet.people.alex.boxSshPort;
            uid = 1000;
          };
          sam = {
            address = "10.210.1.2";
            hostAddress = "10.210.1.1";
            memoryMax = "4G";
            sshPort = fleet.people.sam.boxSshPort;
            uid = 1001;
          };
        };
        containerModules = [ agentBoxModule ];
        gpuCards = [
          "main-a"
          "main-b"
        ];
        sessionSourceNetworks = [ fleet.sites.home.network ];
      };

      sitesLogin = {
        forgejo.clientId = "example-sites-forgejo";
        github.clientId = "example-sites-github";
      };
    };

    # Both services default to 8080; keep llama-swap's loopback listener distinct from LiteLLM's.
    services.llama-swap.port = 8081;
  };
}
