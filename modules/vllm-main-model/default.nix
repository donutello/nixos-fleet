{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.mainModel;
  places = lib.length cfg.places.people + cfg.places.shared + cfg.places.helpers;
  configuredMainNames = lib.attrNames (
    lib.filterAttrs (_: card: lib.elem "main" card.roles) config.homelab.gpu.cards
  );
  mainCardNames = lib.attrNames (
    lib.filterAttrs (_: card: !card.out && lib.elem "main" card.roles) config.homelab.gpu.cards
  );
  modelAvailable = configuredMainNames == mainCardNames;
  mainDevices = lib.unique (
    lib.concatMap (name: config.homelab.gpu.deviceFiles.${name}) mainCardNames
  );
  startConditions = if modelAvailable then mainDevices else [ "!/dev/null" ];

  port = 8012;
  modelName = fleet.inference.main.model;
  # Who asks is told by the name they call the model by; vLLM's priority then decides who keeps memory when it runs short.
  aliases = {
    ${modelName} = {
      kind = "person";
      priority = 0;
    };
    # For what runs with a person's token without that person waiting for it.
    main-model-guest = {
      kind = "guest";
      priority = 0;
    };
    main-model-helper = {
      kind = "helper";
      priority = 2;
    };
    main-model-worker = {
      kind = "worker";
      priority = 1;
    };
  };
  placesPort = 8013;
  checkpoint = config.homelab.modelFiles.artifacts.main-model-checkpoint;
  drafter = config.homelab.modelFiles.artifacts.main-model-drafter;

  deployments = lib.mapAttrsToList (name: alias: {
    litellm_params = {
      api_base = "http://127.0.0.1:${toString port}/v1";
      model = "openai/${modelName}";
      inherit (alias) priority;
    };
    model_name = name;
  }) (lib.removeAttrs aliases [ modelName ]);

  # pinned: https://hub.docker.com/r/vllm/vllm-openai/tags
  image = "localhost/main-model:1a001d58-cu129-torchcodec-cpu";
  site = "/usr/local/lib/python3.12/dist-packages";
  vllmRevision = "1a001d584244bd21829a5e5bd4a376ea141c0ce3";

  recipe = pkgs.fetchFromGitHub {
    owner = "misericorde98";
    repo = "a100pro-qwen38-flash-next-vllm";
    # pinned: https://github.com/misericorde98/a100pro-qwen38-flash-next-vllm/commits
    rev = "d4bba8ae3cc43ac2345953d3c8da0a8f36ae5561";
    hash = "sha256-PC7uDrvW/j2giEmnlA1conv3tMfwzw5pLElnk/KpCpE=";
  };

  # Patches apply to the image's own source, not to a newer upstream checkout.
  overlay =
    let
      file =
        path: hash:
        pkgs.fetchurl {
          url = "https://raw.githubusercontent.com/vllm-project/vllm/${vllmRevision}/${path}";
          inherit hash;
        };
      originals = {
        "vllm/model_executor/models/config.py" = "sha256-TJRmQJOf0E9J8eiQpT12Lp7L96GWuZfz+mk7CheO5Nk=";
        "vllm/models/qwen4_exp/common/ngram_embedding.py" =
          "sha256-uaDcoKgQbsavDgMuxKfoHDtDuDk70g1X8GwxSVUe2zI=";
        "vllm/models/qwen4_exp/common/ple.py" = "sha256-WF+rsBoU+AcSUeUokYQ83BNA91tNcXOr9HSOK6h0a3Y=";
        "vllm/models/qwen4_exp/nvidia/hyperconnection.py" =
          "sha256-PPQmcrvyG5egcPyJAd206s+mbbTgWRMYflQx+e6QVgE=";
        "vllm/models/qwen4_exp/nvidia/low_latency_gemm.py" =
          "sha256-LaJFqkV8skQyqtf2Jh6dWoaqPfOeFat6RQUeV93RBWA=";
        "vllm/models/qwen4_exp/nvidia/model.py" = "sha256-FDwLnjfMvYKcfkD3LAPDrf5nwoufloBCf51/Ahqpy3I=";
        "vllm/v1/worker/gpu/spec_decode/rejection_sampler_utils.py" =
          "sha256-7x1AvzEUDrZEqPO3oAM3MgnWqOKX8FnnDqZs9JctjZA=";
      };
    in
    pkgs.runCommand "main-model-vllm-overlay" { nativeBuildInputs = [ pkgs.patch ]; } ''
      ${lib.concatLines (
        lib.mapAttrsToList (path: hash: "install -Dm644 ${file path hash} $out/${path}") originals
      )}
      for patch in ${recipe}/overlay/patches/*.diff; do
        patch -s -p1 -d "$out" < "$patch"
      done
      # vllm-project/vllm#66048: rejected drafts could read past a request's logits and kill the worker. A newer image has it.
      patch -s -p1 -d "$out" < ${./rejection-sampler-race.patch}
      cp ${recipe}/overlay/files/sm80_hc.py $out/vllm/models/qwen4_exp/nvidia/
      cp ${recipe}/overlay/files/sm80_route.py $out/vllm/models/qwen4_exp/nvidia/
      cp ${recipe}/overlay/files/sm80_se.py $out/vllm/models/qwen4_exp/nvidia/
    '';

  overlayFiles = [
    "vllm/model_executor/models/config.py"
    "vllm/models/qwen4_exp/common/ngram_embedding.py"
    "vllm/models/qwen4_exp/common/ple.py"
    "vllm/models/qwen4_exp/nvidia/hyperconnection.py"
    "vllm/models/qwen4_exp/nvidia/low_latency_gemm.py"
    "vllm/models/qwen4_exp/nvidia/model.py"
    "vllm/models/qwen4_exp/nvidia/sm80_hc.py"
    "vllm/models/qwen4_exp/nvidia/sm80_route.py"
    "vllm/models/qwen4_exp/nvidia/sm80_se.py"
    "vllm/v1/worker/gpu/spec_decode/rejection_sampler_utils.py"
  ];

  p2pScript = pkgs.writeText "main-model-p2p-check.py" ''
    import os
    import sys

    import torch
    import torch.distributed as dist
    import torch.multiprocessing as mp

    PATTERN_WORDS = 256 * 1024 * 1024 // 4


    def check_nccl(rank):
        os.environ["MASTER_ADDR"] = "127.0.0.1"
        os.environ["MASTER_PORT"] = "29511"
        torch.cuda.set_device(rank)
        dist.init_process_group("nccl", rank=rank, world_size=2)
        value = torch.tensor([float(rank + 1)], device="cuda")
        dist.all_reduce(value)
        if value.item() != 3.0:
            raise RuntimeError("NCCL all-reduce returned the wrong sum")
        dist.destroy_process_group()


    def main():
        if torch.cuda.device_count() != 2:
            raise RuntimeError("P2P validation requires exactly two visible cards")
        for source in (0, 1):
            target = 1 - source
            if not torch.cuda.can_device_access_peer(source, target):
                raise RuntimeError(f"The driver refused peer access from {source} to {target}")

        # Exercise the driver-approved path before the model trusts it with live traffic.
        for source in (0, 1):
            target = 1 - source
            with torch.cuda.device(source):
                values = torch.arange(PATTERN_WORDS, dtype=torch.int32, device="cuda")
            with torch.cuda.device(target):
                received = torch.empty_like(values, device="cuda")
                received.copy_(values)
                expected = values.to(device=received.device)
                mismatches = torch.count_nonzero(received != expected).item()
            if mismatches:
                raise RuntimeError(
                    f"P2P copy from {source} to {target} corrupted {mismatches} words"
                )
            del expected, received, values
            torch.cuda.empty_cache()

        mp.spawn(check_nccl, nprocs=2, join=True)
        print("RESULT: P2P COPIES CORRECTLY", flush=True)
        return 0


    if __name__ == "__main__":
        sys.exit(main())
  '';

  p2pCheck = pkgs.writeShellScript "main-model-p2p-check" ''
    exec ${config.virtualisation.podman.package}/bin/podman run \
      --rm \
      --pull=never \
      --name=main-model-p2p-check \
      --network=host \
      --ipc=host \
      --device=nvidia.com/gpu=all \
      --env=CUDA_DEVICE_ORDER=PCI_BUS_ID \
      --env=CUDA_VISIBLE_DEVICES=0,1 \
      --env=NCCL_P2P_LEVEL=SYS \
      --env=NCCL_IB_DISABLE=1 \
      --env=NCCL_SHM_DISABLE=1 \
      --volume=${p2pScript}:/run/main-model-p2p-check.py:ro \
      --entrypoint=python3 \
      ${image} /run/main-model-p2p-check.py
  '';
in
{
  imports = [
    ../litellm-gateway
    ../gpu-drivers-and-unlock
    ../model-files
  ];

  options.homelab.mainModel.places = {
    helpers = lib.mkOption {
      default = 2;
      description = "How many of the model's places are for helper work, such as notes and reading web pages.";
      type = lib.types.ints.positive;
    };
    people = lib.mkOption {
      default = [ ];
      description = "The people who each have a place of their own, which no queue can take.";
      type = lib.types.listOf lib.types.str;
    };
    shared = lib.mkOption {
      default = 4;
      description = "How many places the queues' workers share, after people's further sessions and other callers.";
      type = lib.types.ints.positive;
    };
  };

  options.homelab.mainModel.sharedPinnedTable = lib.mkOption {
    default = false;
    description = ''
      Whether both card processes share one pinned host-memory table. The default keeps the measured
      per-process copies. Sharing requires a loader implementation that publishes and maps the same
      pinned allocation in both processes.
    '';
    type = lib.types.bool;
  };

  config = {
    assertions = [
      {
        assertion = cfg.places.people != [ ];
        message = "homelab.mainModel.places.people must name whoever has a place of their own on the main model.";
      }
      {
        assertion = lib.length configuredMainNames == 2;
        message = "main-model requires exactly two configured cards with the main role.";
      }
      {
        assertion = !cfg.sharedPinnedTable;
        message = "main-model.sharedPinnedTable cannot be enabled without a cross-process table loader.";
      }
    ];

    hardware.nvidia-container-toolkit.enable = true;

    homelab = {
      aiGateway.models.${modelName} = {
        apiBase = "http://127.0.0.1:${toString port}/v1";
        model = modelName;
      };

      proxy."ai-${config.networking.hostName}".port = placesPort;

      modelFiles.artifacts = {
        main-model-checkpoint = {
          consumers = [ "podman-flash-next.service" ];
          repo = "densohax/Qwen3.8-Flash-Next-heretic2-W4A16-FP8PLE";
          # pinned: https://huggingface.co/densohax/Qwen3.8-Flash-Next-heretic2-W4A16-FP8PLE/commits/main
          # Report a new revision rather than fetching it unattended.
          revision = "705a2ce7f529f61bcd94723bcde66866e0b63286";
        };
        main-model-drafter = {
          consumers = [ "podman-flash-next.service" ];
          repo = "incoai/Qwen3.8-Flash-Next-DFlash2";
          # pinned: https://huggingface.co/incoai/Qwen3.8-Flash-Next-DFlash2/commits/main
          # Report a new revision rather than fetching it unattended.
          revision = "a22a1744e85c17364dcc54a6a420af7135d4c7f6";
        };
      };
    };

    # The typed gateway registry has no priority field; LiteLLM passes this deployment's extra parameter to vLLM.
    services.litellm.settings.model_list = lib.mkAfter deployments;

    systemd.services = {
      main-model-places = {
        description = "Keep the line for the main model's places";
        environment.PLACES = builtins.toJSON {
          inherit (cfg.places) helpers people shared;
          models = lib.mapAttrs (_: alias: alias.kind) aliases;
          port = placesPort;
          upstream = "http://127.0.0.1:${toString config.services.litellm.port}";
        };
        serviceConfig = {
          CapabilityBoundingSet = "";
          DynamicUser = true;
          ExecStart = "${pkgs.python3.withPackages (ps: [ ps.aiohttp ])}/bin/python3 ${./places.py}";
          NoNewPrivileges = true;
          PrivateDevices = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          Restart = "always";
          RestrictAddressFamilies = [ "AF_INET" ];
        };
        wantedBy = [ "multi-user.target" ];
      };
      main-model-report = {
        after = [ "podman-flash-next.service" ];
        requires = [ "podman-flash-next.service" ];
        script = ''
          status=0
          report="$(${pkgs.python3}/bin/python3 ${./benchmark.py} \
            --url http://127.0.0.1:${toString port}/v1 \
            --model ${modelName} \
            --corpus ${pkgs.path}/nixos/modules/services \
            --results-dir /var/lib/main-model/results \
            report --label post-start --start-timeout 3600)" || status=$?
          key="main-model-report-$(date +%s)"
          delivery=0
          if [ -n "$report" ]; then
            /run/current-system/sw/bin/post-alert raise "$key" "${config.networking.hostName}: main-model $report" || delivery=$?
          else
            /run/current-system/sw/bin/post-alert raise "$key" \
              "${config.networking.hostName}: main-model post-start check failed; see main-model-report.service" \
              || delivery=$?
          fi
          if [ "$status" -ne 0 ]; then
            exit "$status"
          fi
          exit "$delivery"
        '';
        serviceConfig = {
          StateDirectory = "main-model";
          TimeoutStartSec = "infinity";
          Type = "oneshot";
        };
      };

      podman-flash-next = {
        after = [ "nvidia-container-toolkit-cdi-generator.service" ];
        postStart = "${pkgs.systemd}/bin/systemctl start --no-block main-model-report.service";
        restartTriggers = [
          checkpoint.revision
          drafter.revision
          image
          overlay
          p2pScript
        ];
        serviceConfig = {
          CacheDirectory = "main-model";
          ExecStartPre = lib.mkAfter [ p2pCheck ];
          # The server needs only loopback for its clients and NCCL; a media URL cannot make it fetch elsewhere.
          IPAddressAllow = "localhost";
          IPAddressDeny = "any";
          # An engine that exits with status zero must still be restarted for its waiting clients.
          RestartForceExitStatus = "0";
        };
        unitConfig.ConditionPathExists = startConditions;
        wants = [ "nvidia-container-toolkit-cdi-generator.service" ];
      };
    };

    virtualisation = {
      oci-containers = {
        backend = "podman";
        containers.main-model = {
          autoStart = modelAvailable;
          cmd = [
            "/model"
            "--served-model-name=${modelName}"
            "--host=127.0.0.1"
            "--port=${toString port}"
            "--tensor-parallel-size=2"
            "--enable-expert-parallel"
            "--max-model-len=${toString fleet.inference.main.contextTokens}"
            "--max-num-seqs=${toString places}"
            "--max-num-batched-tokens=8192"
            # Ordinary requests retain priority zero; the helper alias assigns a later priority.
            "--scheduling-policy=priority"
            "--gpu-memory-utilization=0.88"
            "--enable-prefix-caching"
            "--mamba-ssm-cache-dtype=float32"
            ''--override-generation-config={"temperature":1.0,"top_p":0.95,"top_k":20,"min_p":0.0,"repetition_penalty":1.0}''
            ''--default-chat-template-kwargs={"reasoning_effort":"medium"}''
            "--trust-remote-code"
            "--reasoning-parser=qwen3"
            "--enable-auto-tool-choice"
            "--tool-call-parser=qwen3_coder"
            "--block-size=1680"
            ''--speculative-config={"method":"dflash","model":"/drafter","num_speculative_tokens":7}''
            # A non-matching allow-list rejects every remote media URL while inline data URLs still work.
            "--allowed-media-domains=disabled.invalid"
          ];
          environment = {
            A100PRO_PLE_EXACT_PIN = "1";
            A100PRO_SM80_GEMV = "1";
            A100PRO_SM80_HC = "1";
            A100PRO_SM80_SE = "1";
            CUDA_DEVICE_ORDER = "PCI_BUS_ID";
            CUDA_VISIBLE_DEVICES = "0,1";
            HF_HUB_DISABLE_IMPLICIT_TOKEN = "1";
            HF_HUB_DISABLE_TELEMETRY = "1";
            HF_HUB_OFFLINE = "1";
            NCCL_IB_DISABLE = "1";
            NCCL_P2P_LEVEL = "SYS";
            NCCL_SHM_DISABLE = "1";
            TRANSFORMERS_OFFLINE = "1";
            VLLM_EXECUTE_MODEL_TIMEOUT_SECONDS = "3600";
            VLLM_MEDIA_URL_ALLOW_REDIRECTS = "0";
            VLLM_NO_USAGE_STATS = "1";
          };
          extraOptions = [
            "--device=nvidia.com/gpu=all"
            "--ipc=host"
            "--network=host"
          ];
          inherit image;
          pull = "never";
          # The card module supplies presence gating for the model through this unit name.
          serviceName = "podman-flash-next";
          volumes = [
            "/var/cache/main-model:/root/.cache/vllm"
            "${drafter.path}:/drafter:ro"
            "${checkpoint.path}:/model:ro"
          ]
          ++ map (file: "${overlay}/${file}:${site}/${file}:ro") overlayFiles;
        };
      };
      podman.enable = true;
    };
  };
}
