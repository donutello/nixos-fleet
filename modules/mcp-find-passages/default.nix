{
  fleet,
  lib,
  pkgs,
  ...
}:

let
  pythonEnvironment = pkgs.python3.withPackages (python: [
    python.httpx
    python.mcp
    python.numpy
  ]);
  serverDirectory = ./.;
  environment = {
    PATH = lib.makeBinPath [
      pkgs.pandoc
      pkgs.poppler-utils
    ];
    SOURCES_EMBED_MODEL = fleet.inference.helpers.embedding;
    SOURCES_EMBED_URL = fleet.inference.helpers.baseUrl;
    SOURCES_MODEL = "main-model-helper";
    SOURCES_URL = fleet.inference.main.baseUrl;
  };
in
{
  imports = [ ../mcp-servers ];

  config.homelab.mcp.find-passages = {
    enabledByDefault = true;
    command = [
      "${pythonEnvironment}/bin/python3"
      "${serverDirectory}/server.py"
    ];
    inherit environment;
  };
}
