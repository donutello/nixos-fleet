{
  fleet,
  lib,
  pkgs,
  ...
}:

let
  # Trilium's built-in server speaks Streamable HTTP, while registry entries are stdio child processes.
  stdioLauncher =
    devbox:
    pkgs.writeShellScriptBin "trilium-mcp-stdio" ''
      set -euo pipefail

      credentialFile="$HOME/.config/trilium-mcp/etapi-token"
      if [ ! -s "$credentialFile" ]; then
        printf 'Create a non-empty %s with an ETAPI token; see the mcp-use-trilium README.\n' "$credentialFile" >&2
        exit 1
      fi

      # Registry launchers are world-readable, so the notebook token is read only when its person starts the server.
      API_ACCESS_TOKEN="$(< "$credentialFile")"
      export API_ACCESS_TOKEN
      exec ${lib.getExe pkgs.mcp-proxy} \
        ${lib.escapeShellArg "https://notes-${devbox.user}.${fleet.domain}/mcp"} \
        --transport=streamablehttp
    '';

  boxModule =
    { devbox, ... }:
    {
      imports = [ ../mcp-servers ];

      config = lib.mkIf (lib.elem devbox.user fleet.notebooks.people) {
        homelab.mcp.use-trilium = {
          command = [ (lib.getExe (stdioLauncher devbox)) ];
          enabledByDefault = false;
        };
      };
    };
in
{
  config.homelab.devbox.containerModules = [ boxModule ];
}
