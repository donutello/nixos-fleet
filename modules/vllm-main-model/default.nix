{
  config,
  fleet,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.homelab.mainModel;
  # The port reserves its buffers by this number: with 8 a short prompt already ends the server. places.py lets fewer through.
  slots = 16;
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

  deployments = lib.mapAttrsToList (name: alias: {
    litellm_params = {
      api_base = "http://127.0.0.1:${toString port}/v1";
      model = "openai/${modelName}";
      inherit (alias) priority;
    };
    model_name = name;
  }) (lib.removeAttrs aliases [ modelName ]);

  # Built by hand from ./image, as the README says.
  image = "localhost/main-model:1ebed98-mc2-i";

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
        assertion = places <= slots;
        message = "homelab.mainModel.places adds up to more requests than the model server takes.";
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
          # The repository may gain the same weights in other formats.
          allowPatterns = [
            "LICENSE.md"
            "README.md"
            "consolidated*"
            "params.json"
            "tekken.json"
          ];
          consumers = [ "podman-main-model.service" ];
          repo = "mistralai/NemoChonk-Nano-95B-A7B-Preview";
          # pinned: https://huggingface.co/mistralai/NemoChonk-Nano-95B-A7B-Preview/commits/main
          # Report a new revision rather than fetching it unattended.
          revision = "001e8a39c5a0559a4da5683056bcc5547f0a2a18";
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
        after = [ "podman-main-model.service" ];
        requires = [ "podman-main-model.service" ];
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

      podman-main-model = {
        after = [ "nvidia-container-toolkit-cdi-generator.service" ];
        postStart = "${pkgs.systemd}/bin/systemctl start --no-block main-model-report.service";
        restartTriggers = [
          checkpoint.revision
          image
          p2pScript
        ];
        serviceConfig = {
          # The kernels compiled at the first start; without them every start takes minutes longer.
          CacheDirectory = [
            "main-model/cache"
            "main-model/triton"
          ];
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
            "--tokenizer-mode=mistral"
            "--config-format=mistral"
            "--load-format=mistral"
            "--tensor-parallel-size=2"
            "--max-model-len=${toString fleet.inference.main.contextTokens}"
            "--gpu-memory-utilization=0.90"
            "--kv-cache-dtype=fp8_ds_mla"
            "--max-num-seqs=${toString slots}"
            "--max-num-batched-tokens=16896"
            # Ordinary requests retain priority zero; the helper alias assigns a later priority.
            "--scheduling-policy=priority"
            "--reasoning-parser=mistral"
            "--tool-call-parser=mistral"
            "--enable-auto-tool-choice"
            ''--limit-mm-per-prompt={"image":4}''
            "--sparse-indexer-topk-backend=per_row"
            ''--speculative-config={"method":"mtp","num_speculative_tokens":2,"draft_lm_head_quantization":"nvfp4","use_local_argmax_reduction":true}''
            "--enable-dbo"
            "--dbo-prefill-token-threshold=2048"
            "--dbo-decode-token-threshold=1000000"
            ''--override-generation-config={"temperature":1.0,"top_p":1.0,"min_p":0.005}''
            # A long prompt is read in pieces with the others' answers in between: whole, it nearly stops them. Both
            # are needed. 4224 is six prefill chunks of 704 and stays above the DBO prefill threshold.
            "--long-prefill-token-threshold=4224"
            "--prefill-schedule-interval=32"
            # A non-matching allow-list rejects every remote media URL while inline data URLs still work.
            "--allowed-media-domains=disabled.invalid"
          ];
          environment = {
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
            VLLM_MISTRAL_ROUTED_MOE_OVERLAP = "1";
            VLLM_ML5_ONLINE_MXFP8 = "self_attn\\.(wqkv_gate|o_proj)$";
            VLLM_NO_USAGE_STATS = "1";
            VLLM_SM80_CE_ALLREDUCE = "1";
            VLLM_SM80_CE_ALLREDUCE_INT8 = "1";
            VLLM_SM80_LL_ALLREDUCE = "1";
          };
          extraOptions = [
            "--device=nvidia.com/gpu=all"
            "--ipc=host"
            "--network=host"
          ];
          inherit image;
          pull = "never";
          volumes = [
            "/var/cache/main-model/cache:/root/.cache"
            "/var/cache/main-model/triton:/root/.triton"
            "${checkpoint.path}:/model:ro"
          ];
        };
      };
      podman.enable = true;
    };
  };
}
