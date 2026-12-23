{
  fleet,
  pkgs,
  ...
}:

{
  imports = [ ../mcp-servers ];

  config.homelab.mcp.make-pictures = {
    command = [
      "${
        pkgs.python3.withPackages (ps: [
          ps.httpx
          ps.mcp
        ])
      }/bin/python3"
      "${./server.py}"
    ];
    enabledByDefault = false;
    environment = {
      IMAGE_MODEL = fleet.inference.helpers.image;
      IMAGE_URL = fleet.inference.helpers.baseUrl;
    };
  };
}
