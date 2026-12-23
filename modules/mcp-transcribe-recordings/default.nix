{ fleet, pkgs, ... }:

{
  config.homelab.mcp.transcribe-recordings = {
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
      TRANSCRIBE_BASE_URL = fleet.inference.helpers.baseUrl;
      TRANSCRIBE_MODEL_MULTILINGUAL = fleet.inference.helpers.speechToText.multilingual;
      TRANSCRIBE_MODEL_RUSSIAN = fleet.inference.helpers.speechToText.russian;
    };
  };
}
