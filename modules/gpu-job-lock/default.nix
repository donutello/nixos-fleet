{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab;
  llamaSwap = config.services.llama-swap;
  helpers = fleet.inference.helpers or { };
  onDemandModels =
    lib.optional (helpers ? image) helpers.image
    ++ lib.optionals (helpers ? speechToText) (lib.attrValues helpers.speechToText);
  llamaSwapEnabled = llamaSwap.enable && onDemandModels != [ ];

  lockDirectory = dirOf cfg.gpuLock;
  controlSocket = "${lockDirectory}/control.sock";

  searchCommand =
    if helpers ? embedding then llamaSwap.settings.models.${helpers.embedding}.cmd or "" else "";
  searchCommandWords = lib.splitString " " searchCommand;
  # Model commands start with the gpu macro. The resident search command's executable is the one exempt from locking.
  searchProgram =
    if
      helpers ? embedding
      && builtins.length searchCommandWords > 1
      && builtins.head searchCommandWords == "\${gpu}"
    then
      builtins.elemAt searchCommandWords 1
    else
      null;

  control = pkgs.writeScript "gpu-lock-control" ''
    #!${pkgs.python3}/bin/python3
    import http.client
    import os
    import urllib.parse
    from http.server import BaseHTTPRequestHandler
    from socketserver import UnixStreamServer

    models = frozenset(os.environ["GPU_LOCK_MODELS"].splitlines())
    port = int(os.environ["LLAMA_SWAP_PORT"])
    socket_path = os.environ["GPU_LOCK_SOCKET"]


    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            prefix = "/api/models/unload/"
            model = urllib.parse.unquote(self.path.removeprefix(prefix))
            if not self.path.startswith(prefix) or model not in models:
                self.send_error(404)
                return

            upstream = http.client.HTTPConnection("127.0.0.1", port)
            try:
                upstream.request(
                    "POST",
                    prefix + urllib.parse.quote(model, safe=""),
                )
                response = upstream.getresponse()
                body = response.read()
                self.send_response(response.status)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            finally:
                upstream.close()

        def log_message(self, format, *args):
            pass


    if os.path.exists(socket_path):
        os.unlink(socket_path)
    server = UnixStreamServer(socket_path, Handler)
    os.chmod(socket_path, 0o666)
    try:
        server.serve_forever()
    finally:
        server.server_close()
        if os.path.exists(socket_path):
            os.unlink(socket_path)
  '';

  gpuRun = pkgs.writeShellApplication {
    meta.mainProgram = "gpu-run";
    name = "gpu-run";
    runtimeInputs = [
      pkgs.curl
      pkgs.util-linux
    ];
    text = ''
      if [ "$#" -eq 0 ]; then
        echo "usage: gpu-run <command> [argument ...]" >&2
        exit 64
      fi

      if [ "''${GPU_LOCK_MODEL:-}" = 1 ]; then
        ${lib.optionalString (searchProgram != null) ''
          case "$1" in
            ${lib.escapeShellArg searchProgram})
              exec "$@"
              ;;
          esac
        ''}
        exec flock --shared --no-fork ${lib.escapeShellArg cfg.gpuLock} "$@"
      fi

      ${lib.optionalString (onDemandModels != [ ]) ''
        if ${if llamaSwapEnabled then "true" else "[ -S ${controlSocket} ]"}; then
          for model in ${lib.escapeShellArgs onDemandModels}; do
            curl --fail --silent --show-error --output /dev/null \
              --unix-socket ${lib.escapeShellArg controlSocket} \
              --request POST "http://localhost/api/models/unload/$model"
          done
        fi
      ''}

      # The exclusive lock, not the unload responses, waits for every shared holder to exit and release the card.
      exec flock --no-fork ${lib.escapeShellArg cfg.gpuLock} "$@"
    '';
  };
in
{
  options.homelab = {
    gpuLock = lib.mkOption {
      default = "/run/gpu-queue/lock";
      type = lib.types.str;
      description = "The host-local flock file shared by every cooperating compute-card consumer.";
    };
    gpuRun = lib.mkOption {
      default = gpuRun;
      readOnly = true;
      type = lib.types.package;
      description = "A package providing gpu-run for exclusive jobs and shared llama-swap model holds.";
    };
  };

  config = {
    assertions = [
      {
        assertion = !llamaSwapEnabled || !helpers ? embedding || searchProgram != null;
        message = "homelab.gpuRun: the resident search model command must start with the gpu macro followed by its executable.";
      }
    ];

    environment.systemPackages = [ gpuRun ];

    systemd = {
      services = {
        gpu-lock-control = {
          enable = llamaSwapEnabled;
          after = [ "llama-swap.service" ];
          description = "Forward only on-demand model unloads to llama-swap";
          environment = {
            GPU_LOCK_MODELS = lib.concatStringsSep "\n" onDemandModels;
            GPU_LOCK_SOCKET = controlSocket;
            LLAMA_SWAP_PORT = toString llamaSwap.port;
          };
          serviceConfig = {
            ExecStart = control;
            Restart = "on-failure";
            UMask = "0000";
          };
          wantedBy = [ "multi-user.target" ];
        };

        # Model processes inherit this marker; gpu-run can then distinguish them from jobs requesting exclusive use.
        llama-swap.environment.GPU_LOCK_MODEL = "1";
      };

      # System services and unprivileged box users must be able to open the same root-owned lock file and control socket.
      tmpfiles.rules = [
        "d ${lockDirectory} 0755 root root - -"
        "f ${cfg.gpuLock} 0666 root root - -"
      ];
    };
  };
}
