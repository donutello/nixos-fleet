{
  fleet,
  pkgs,
  ...
}:

let
  python = pkgs.python3.withPackages (ps: [
    ps.httpx
    ps.mcp
  ]);
in
{
  imports = [ ../mcp-servers ];

  config.homelab.mcp.look-at-pictures = {
    command = [
      "${python}/bin/python3"
      "${./server.py}"
    ];
    enabledByDefault = true;
    environment = {
      FFMPEG = "${pkgs.ffmpeg-headless}/bin/ffmpeg";
      FFPROBE = "${pkgs.ffmpeg-headless}/bin/ffprobe";
      VISION_LOOK_BASE_URL = fleet.inference.main.baseUrl;
      VISION_LOOK_MODEL = fleet.inference.main.model;
    };
    rules = ./rules.md;
  };
}
