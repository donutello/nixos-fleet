{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.transcription;
  speech = fleet.inference.helpers.speechToText;
  apiBase = "http://127.0.0.1:${toString config.services.llama-swap.port}/v1";
  artifacts = config.homelab.modelFiles.artifacts;

  gigaamSource = builtins.fetchGit {
    url = "https://github.com/salute-developers/GigaAM";
    # pinned: https://github.com/salute-developers/GigaAM/commits/master
    rev = "7447938d791c4f3e643386ee22c33777004293a5";
  };

  python = pkgs.python3.override {
    packageOverrides = final: _: {
      gigaam = final.buildPythonPackage {
        pname = "gigaam";
        version = "0.2.0";
        pyproject = true;
        src = gigaamSource;
        build-system = [ final.setuptools ];
        dependencies = with final; [
          hydra-core
          numba
          numpy
          omegaconf
          onnx
          onnxruntime
          pyannote-audio
          pyarrow
          sentencepiece
          soundfile
          torch
          torchaudio
          torchcodec
          tqdm
          transformers
        ];
        # The channel's maintained torch, ONNX and pyannote versions replace the upstream exact-version constraints.
        pythonRelaxDeps = true;
        # Upstream's tests download model checkpoints.
        doCheck = false;
      };
    };
  };

  pythonEnvironment = python.withPackages (
    packages: with packages; [
      fastapi
      faster-whisper
      gigaam
      pyannote-audio
      python-multipart
      uvicorn
    ]
  );

  gigaamDirectory = "${cfg.directory}/gigaam";
  gigaamBaseUrl = "https://cdn.chatwm.opensmodel.sberdevices.ru/GigaAM";
  gigaamCheckpointMd5 = "2730de7545ac43ad256485a462b0a27a";

  transcriptionServer = pkgs.writeShellApplication {
    name = "transcription-server";
    runtimeInputs = [ pkgs.ffmpeg ];
    text = ''
      export HF_HUB_DISABLE_IMPLICIT_TOKEN=1
      export HF_HUB_DISABLE_TELEMETRY=1
      export HF_HUB_OFFLINE=1
      export LD_LIBRARY_PATH="/run/opengl-driver/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      export TRANSFORMERS_OFFLINE=1
      export TRANSCRIPTION_DIARIZATION=${lib.escapeShellArg artifacts.diarization-pipeline.path}
      export TRANSCRIPTION_GIGAAM=${lib.escapeShellArg gigaamDirectory}
      export TRANSCRIPTION_SEGMENTATION=${lib.escapeShellArg artifacts.longform-vad.path}
      export TRANSCRIPTION_WHISPER=${lib.escapeShellArg artifacts.multilingual-speech.path}
      exec ${pythonEnvironment}/bin/python3 ${./server.py} "$@"
    '';
  };

  gigaamPrefetch = pkgs.writeShellApplication {
    name = "prefetch-transcription-files";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
    ];
    text = ''
      directory=${lib.escapeShellArg gigaamDirectory}
      checkpoint="$directory/v3_e2e_rnnt.ckpt"
      tokenizer="$directory/v3_e2e_rnnt_tokenizer.model"
      mkdir -p "$directory"

      fetch() {
        url="$1"
        destination="$2"
        expected_hash="''${3:-}"
        if [ -f "$destination" ]; then
          return
        fi

        temporary=$(mktemp "$directory/.download.XXXXXX")
        if ! curl --fail --location --silent --show-error --retry 3 --output "$temporary" "$url"; then
          rm -f "$temporary"
          return 1
        fi
        if [ -n "$expected_hash" ] && ! printf '%s  %s\n' "$expected_hash" "$temporary" | md5sum --check; then
          rm -f "$temporary"
          return 1
        fi
        chmod 0444 "$temporary"
        mv "$temporary" "$destination"
      }

      fetch "${gigaamBaseUrl}/v3_e2e_rnnt.ckpt" "$checkpoint" "${gigaamCheckpointMd5}"
      fetch "${gigaamBaseUrl}/v3_e2e_rnnt_tokenizer.model" "$tokenizer"
      printf '%s  %s\n' "${gigaamCheckpointMd5}" "$checkpoint" | md5sum --check
    '';
  };
in
{
  imports = [
    ../litellm-gateway
    ../gpu-job-lock
    ../model-files
  ];

  options.homelab.transcription.directory = lib.mkOption {
    default = "/var/lib/transcription";
    description = "Persistent storage for speech-model files that are not Hub artifacts.";
    type = lib.types.str;
  };

  config = {
    age.secrets.transcribe-hf.file = secrets + "/${config.networking.hostName}/transcribe-hf.age";

    assertions = [
      {
        assertion = lib.hasPrefix "/" cfg.directory && cfg.directory != "/";
        message = "homelab.transcription.directory must be an absolute, non-root directory.";
      }
      {
        assertion = speech.multilingual != speech.russian;
        message = "The multilingual and Russian transcription model IDs must be distinct.";
      }
    ];

    environment.systemPackages = [ gigaamPrefetch ];

    homelab = {
      aiGateway.models = {
        ${speech.multilingual} = {
          inherit apiBase;
          mode = "audio_transcription";
          model = speech.multilingual;
        };
        ${speech.russian} = {
          inherit apiBase;
          mode = "audio_transcription";
          model = speech.russian;
        };
      };

      modelFiles = {
        artifacts = {
          diarization-pipeline = {
            consumers = [ "llama-swap.service" ];
            gated = true;
            repo = "pyannote/speaker-diarization-community-1";
            # pinned: https://huggingface.co/pyannote/speaker-diarization-community-1/commits/main
            revision = "3533c8cf8e369892e6b79ff1bf80f7b0286a54ee";
          };
          longform-vad = {
            consumers = [ "llama-swap.service" ];
            gated = true;
            repo = "pyannote/segmentation-3.0";
            # pinned: https://huggingface.co/pyannote/segmentation-3.0/commits/main
            revision = "e66f3d3b9eb0873085418a7b813d3b369bf160bb";
          };
          multilingual-speech = {
            consumers = [ "llama-swap.service" ];
            repo = "Systran/faster-whisper-large-v3";
            # pinned: https://huggingface.co/Systran/faster-whisper-large-v3/commits/main
            revision = "edaa852ec7e145841d8ffdb056a99866b5f0a478";
          };
        };
        tokenFile = config.age.secrets.transcribe-hf.path;
      };
    };

    # Torch, CTranslate2 and ONNX Runtime must be built with the channel's default CUDA capabilities.
    nixpkgs.config.cudaSupport = true;

    services = {
      llama-swap = {
        enable = true;
        listenAddress = "127.0.0.1";
        openFirewall = false;
        settings = {
          globalTTL = 300;
          # A speech request can wait for an exclusive CUDA job to release the card.
          healthCheckTimeout = 3600;
          logToStdout = "proxy,upstream";
          macros.gpu = lib.getExe config.homelab.gpuRun;
          models = {
            ${speech.multilingual} = {
              checkEndpoint = "/health";
              cmd = "\${gpu} ${transcriptionServer}/bin/transcription-server --route multilingual --model-id ${speech.multilingual} --port \${PORT}";
              proxy = "http://127.0.0.1:\${PORT}";
            };
            ${speech.russian} = {
              checkEndpoint = "/health";
              cmd = "\${gpu} ${transcriptionServer}/bin/transcription-server --route russian --model-id ${speech.russian} --port \${PORT}";
              proxy = "http://127.0.0.1:\${PORT}";
            };
          };
        };
      };

      nginx.virtualHosts."ai-${config.networking.hostName}.${fleet.domain}".locations."= /v1/audio/transcriptions" =
        {
          # The direct route preserves speaker controls and the nonstandard speaker response fields.
          extraConfig = config.homelab.aiGateway.guard + "client_max_body_size 0;";
          proxyPass = "http://127.0.0.1:${toString config.services.llama-swap.port}";
        };
    };

    systemd = {
      services = {
        llama-swap = {
          after = [ "transcription-model-files.service" ];
          requires = [ "transcription-model-files.service" ];
          serviceConfig = {
            IPAddressAllow = "localhost";
            IPAddressDeny = "any";
          };
        };

        transcription-model-files = {
          after = [ "network-online.target" ];
          before = [ "llama-swap.service" ];
          description = "Fetch and verify the long-form speech model files";
          restartTriggers = [ gigaamPrefetch ];
          script = "${gigaamPrefetch}/bin/prefetch-transcription-files";
          serviceConfig = {
            CapabilityBoundingSet = "";
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            ReadWritePaths = [ cfg.directory ];
            RemainAfterExit = true;
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
            ];
            Type = "oneshot";
            UMask = "0022";
          };
          wantedBy = [ "multi-user.target" ];
          wants = [ "network-online.target" ];
        };
      };

      tmpfiles.rules = [ "d ${cfg.directory} 0755 root root - -" ];
    };
  };
}
