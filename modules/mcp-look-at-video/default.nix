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

  config.homelab.mcp.look-at-video = {
    command = [
      "${python}/bin/python3"
      "${./server.py}"
    ];
    enabledByDefault = false;
    environment = {
      FFMPEG = "${pkgs.ffmpeg-headless}/bin/ffmpeg";
      FFPROBE = "${pkgs.ffmpeg-headless}/bin/ffprobe";
      VIDEO_BASE_URL = fleet.inference.main.baseUrl;
      VIDEO_MODEL = fleet.inference.main.model;
    };
  };
}
