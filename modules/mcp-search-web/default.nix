{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.agentBrowser;
  python = pkgs.python3.withPackages (ps: [
    ps.httpx
    ps.mcp
    ps.websockets
  ]);
in
{
  imports = [
    ../mcp-servers
    ../mcp-drive-browser
  ];

  options.homelab.webSearch = {
    noticeCommand = lib.mkOption {
      description = "Per-person notice executable, called with one message argument and no credentials in its environment.";
      type = lib.types.str;
    };
  };

  config = {
    assertions = [
      {
        assertion = cfg.pageUrl != null;
        message = "mcp-search-web requires homelab.agentBrowser.pageUrl so captcha notices reach the person's browser page.";
      }
    ];

    homelab.mcp.search-web = {
      command = [
        "${python}/bin/python3"
        "${./server.py}"
      ];

      enabledByDefault = true;
      rules = ./rules.md;

      environment = {
        # Chrome's PDF viewer exposes no text; pdftotext reads the bytes fetched by the tab.
        PATH = lib.makeBinPath [ pkgs.poppler-utils ];
        WEB_CDP = cfg.cdpUrl;
        # This independent gateway alias applies low scheduling priority and the helper concurrency limit.
        WEB_MODEL = "main-model-helper";
        WEB_MODEL_URL = fleet.inference.main.baseUrl;
        WEB_NOTIFY = config.homelab.webSearch.noticeCommand;
      }
      // lib.optionalAttrs (cfg.pageUrl != null) {
        WEB_BROWSER_PAGE = cfg.pageUrl;
      };
    };
  };
}
