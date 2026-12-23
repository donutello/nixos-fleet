{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  helpers = fleet.inference.helpers;
  llamaSwapPort = toString config.services.llama-swap.port;
  apiBase = "http://127.0.0.1:${llamaSwapPort}/v1";
  artifacts = config.homelab.modelFiles.artifacts;
  llamaServer = lib.getExe' pkgs.llama-cpp-cuda "llama-server";
  imageServer = lib.getExe' pkgs.stable-diffusion-cpp-cuda "sd-server";
in
{
  imports = [
    ../litellm-gateway
    ../gpu-job-lock
    ../model-files
  ];

  config = {
    homelab = {
      aiGateway.models = {
        ${helpers.embedding} = {
          inherit apiBase;
          model = helpers.embedding;
        };
        ${helpers.image} = {
          inherit apiBase;
          mode = "image_generation";
          model = helpers.image;
        };
      };

      modelFiles.artifacts = {
        image-diffusion = {
          consumers = [ "llama-swap.service" ];
          files = [ "qwen_image_2.1-Q4_K.gguf" ];
          repo = "leejet/Qwen-Image-2.1-GGUF";
          # pinned: https://huggingface.co/leejet/Qwen-Image-2.1-GGUF/commits/main
          revision = "0bca76da6edd8a18211e9717454615c1bbaaf6ed";
        };
        image-text-reader = {
          consumers = [ "llama-swap.service" ];
          files = [
            "Qwen3VL-8B-Instruct-Q4_K_M.gguf"
            "mmproj-Qwen3VL-8B-Instruct-F16.gguf"
          ];
          repo = "Qwen/Qwen3-VL-8B-Instruct-GGUF";
          # pinned: https://huggingface.co/Qwen/Qwen3-VL-8B-Instruct-GGUF/commits/main
          revision = "f982a07559d4a2f6c8744d840bf6fccab30eea96";
        };
        image-vae = {
          consumers = [ "llama-swap.service" ];
          files = [ "vae/qwen_image_2.1_vae_bf16.safetensors" ];
          repo = "Comfy-Org/Qwen-Image-2.1";
          # pinned: https://huggingface.co/Comfy-Org/Qwen-Image-2.1/commits/main
          revision = "aacf31a6d48e707f352ecba714cee0680da3479b";
        };
        search-model = {
          consumers = [ "llama-swap.service" ];
          files = [ "embeddinggemma-2-Q8_0.gguf" ];
          repo = "ggml-org/embeddinggemma-2-GGUF";
          # pinned: https://huggingface.co/ggml-org/embeddinggemma-2-GGUF/commits/main
          revision = "6ea3e3a309d12a4779cfda98b8c19800d2d5da71";
        };
      };
    };

    services = {
      llama-swap = {
        enable = true;
        listenAddress = "127.0.0.1";
        openFirewall = false;
        settings = {
          globalTTL = 300;
          groups = {
            on-demand = {
              exclusive = false;
              members = [ helpers.image ] ++ lib.attrValues helpers.speechToText;
              swap = true;
            };
            resident = {
              exclusive = false;
              members = [ helpers.embedding ];
              persistent = true;
              swap = false;
            };
          };
          # A request can arrive while an exclusive CUDA job holds the card, so readiness must wait for that job.
          healthCheckTimeout = 3600;
          # Keep model-process failures in the journal without enabling per-request HTTP logging.
          logToStdout = "proxy,upstream";
          macros.gpu = lib.getExe config.homelab.gpuRun;
          models = {
            ${helpers.embedding} = {
              checkEndpoint = "/health";
              # tuned: CMP 90HX 10 GB — one request slot avoids automatic multi-slot KV allocation.
              # A text has to fit one micro-batch whole, and the default of 512 tokens refuses most passages.
              cmd = "\${gpu} ${llamaServer} --model ${artifacts.search-model.path}/embeddinggemma-2-Q8_0.gguf --host 127.0.0.1 --port \${PORT} --ctx-size 8192 --batch-size 2048 --ubatch-size 2048 --embeddings --pooling mean --parallel 1 --no-webui";
              proxy = "http://127.0.0.1:\${PORT}";
              ttl = 0;
            };
            ${helpers.image} = {
              checkEndpoint = "/v1/models";
              cmd = "\${gpu} ${imageServer} --listen-ip 127.0.0.1 --listen-port \${PORT} --diffusion-model ${artifacts.image-diffusion.path}/qwen_image_2.1-Q4_K.gguf --vae ${artifacts.image-vae.path}/vae/qwen_image_2.1_vae_bf16.safetensors --llm ${artifacts.image-text-reader.path}/Qwen3VL-8B-Instruct-Q4_K_M.gguf --llm_vision ${artifacts.image-text-reader.path}/mmproj-Qwen3VL-8B-Instruct-F16.gguf --offload-to-cpu --diffusion-fa --steps 40 --cfg-scale 6.0 --sampling-method euler";
              proxy = "http://127.0.0.1:\${PORT}";
            };
          };
          hooks.on_startup.preload = [ helpers.embedding ];
        };
      };

      # LiteLLM separates image generation from edits; the direct route preserves one public model ID and the multipart form.
      nginx.virtualHosts."ai-${config.networking.hostName}.${fleet.domain}".locations."= /v1/images/edits" =
        {
          extraConfig = config.homelab.aiGateway.guard + "client_max_body_size 0;";
          proxyPass = "http://127.0.0.1:${llamaSwapPort}";
        };
    };

    systemd.services.llama-swap = {
      environment = {
        HF_HUB_DISABLE_IMPLICIT_TOKEN = "1";
        HF_HUB_DISABLE_TELEMETRY = "1";
        HF_HUB_OFFLINE = "1";
        TRANSFORMERS_OFFLINE = "1";
      };
      # Every backend uses local artifacts and loopback clients, so an outbound connection can only be an unexpected fetch.
      serviceConfig = {
        IPAddressAllow = "localhost";
        IPAddressDeny = "any";
      };
    };
  };
}
