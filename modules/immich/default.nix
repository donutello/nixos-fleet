{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  mediaLocation = "/mnt/bulk/immich";
  port = 2283;
  modelCache = "/mnt/bulk/photos-models";

  clipModel = rec {
    hashes = {
      textual = "b80cf0af751533a6712d92247f0ddc0c95208748bc59a1a27f33e67be6864e3b";
      visual = "33a3df41ceef21acdf371af00f6dd0456ec1f9eba24d03a7720f9c3734e40859";
    };
    name = "ViT-B-32__openai";
    repository = "immich-app/${name}";
    # pinned: https://huggingface.co/immich-app/ViT-B-32__openai/commits/main
    revision = "a857c8de2c07bbcfa6646adfcf31b798845afa1e";
  };

  facialModel = rec {
    hashes = {
      detection = "5838f7fe053675b1c7a08b633df49e7af5495cee0493c7dcf6697200b85b5b91";
      recognition = "4c06341c33c2ca1f86781dab0e829f88ad5b64be9fba56e56bc9ebdefc619e43";
    };
    name = "buffalo_l";
    repository = "immich-app/${name}";
    # pinned: https://huggingface.co/immich-app/buffalo_l/commits/main
    revision = "d09715916a0778919a770c343533641e250b8699";
  };

  readinessMarker = "${modelCache}/.ready-${clipModel.revision}-${facialModel.revision}";

  provisionModels = pkgs.writeShellApplication {
    name = "photos-models-provision";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.python3.pkgs.huggingface-hub
    ];
    text = ''
      cache=${modelCache}
      staging="$cache/.staging"
      readiness=${readinessMarker}

      rm -rf "$staging"
      mkdir -p "$staging/clip" "$staging/facial-recognition"
      trap 'rm -rf "$staging"' EXIT
      # The service's user has no home folder to keep a cache in.
      export HF_HOME="$staging/.huggingface"

      hf download ${clipModel.repository} \
        --revision ${clipModel.revision} \
        --local-dir "$staging/clip/${clipModel.name}" \
        --exclude '*.armnn' --exclude '*.rknn'

      hf download ${facialModel.repository} \
        --revision ${facialModel.revision} \
        --local-dir "$staging/facial-recognition/${facialModel.name}" \
        --exclude '*.armnn' --exclude '*.rknn'

      sha256sum --check --status <<EOF
      ${clipModel.hashes.textual}  $staging/clip/${clipModel.name}/textual/model.onnx
      ${clipModel.hashes.visual}  $staging/clip/${clipModel.name}/visual/model.onnx
      ${facialModel.hashes.detection}  $staging/facial-recognition/${facialModel.name}/detection/model.onnx
      ${facialModel.hashes.recognition}  $staging/facial-recognition/${facialModel.name}/recognition/model.onnx
      EOF

      mkdir -p "$cache/clip" "$cache/facial-recognition"
      rm -rf \
        "$cache/clip/${clipModel.name}" \
        "$cache/facial-recognition/${facialModel.name}"
      mv "$staging/clip/${clipModel.name}" "$cache/clip/${clipModel.name}"
      mv "$staging/facial-recognition/${facialModel.name}" \
        "$cache/facial-recognition/${facialModel.name}"

      # A marker belongs to one pair of revisions, so a changed pin cannot start against the previous model set.
      rm -f "$cache"/.ready-*
      touch "$readiness"
    '';
  };
in
{
  imports = [
    ../restic-backup
    ../postgresql
  ];

  config = {
    age.secrets.kanidm-immich = {
      file = secrets + "/shared/kanidm-immich.age";
      # The sign-in module's declaration takes precedence when both services share a host.
      group = lib.mkDefault "root";
      mode = "0400";
      owner = lib.mkDefault "root";
    };

    homelab = {
      backup.folders = [ mediaLocation ];
      database.databases = [ "immich" ];
      proxy.photos = {
        clientMaxBodySize = "32g";
        # Streaming avoids spooling a second copy of a large upload on the proxy.
        extraConfig = ''
          client_body_timeout 10m;
          proxy_request_buffering off;
        '';
        inherit port;
      };
    };

    services = {
      immich = {
        enable = true;
        # Smart search and faces stay on the processor, independently of the compute card's workload.
        accelerationDevices = [ ];
        database.enable = false;
        # Only the local proxy may supply a forwarded client address.
        environment.IMMICH_TRUSTED_PROXIES = "127.0.0.1";
        host = "127.0.0.1";
        machine-learning.environment = {
          # A missing or incomplete model cache must fail rather than turn a service start into a download.
          HF_HUB_OFFLINE = "1";
          MACHINE_LEARNING_CACHE_FOLDER = lib.mkForce modelCache;
          XDG_CACHE_HOME = lib.mkForce modelCache;
        };
        inherit mediaLocation;
        openFirewall = false;
        inherit port;
        settings = {
          # The fleet's database dumps replace the application's duplicate scheduled dumps.
          backup.database.enabled = false;
          machineLearning = {
            clip = {
              enabled = true;
              modelName = clipModel.name;
            };
            enabled = true;
            facialRecognition = {
              enabled = true;
              modelName = facialModel.name;
            };
            # OCR would introduce another unpinned model download; only search and faces are provided here.
            ocr.enabled = false;
          };
          map.enabled = false;
          newVersionCheck.enabled = false;
          oauth = {
            autoLaunch = true;
            autoRegister = true;
            clientId = "immich";
            clientSecret._secret = "/run/agenix/kanidm-immich";
            enabled = true;
            issuerUrl = "https://login.${fleet.domain}/oauth2/openid/immich";
            mobileOverrideEnabled = true;
            mobileRedirectUri = "app.immich:///oauth-callback";
            roleClaim = "immich_role";
            scope = "openid email profile";
            # Kanidm's ES256 signatures cannot be validated with Immich's RS256 default.
            signingAlgorithm = "ES256";
            storageLabelClaim = "preferred_username";
          };
          passwordLogin.enabled = false;
          server.externalDomain = "https://photos.${fleet.domain}";
        };
      };

      postgresql = {
        extensions = ps: [
          ps.pgvector
          ps.vectorchord
        ];
        settings = {
          search_path = "\"$user\", public, vectors";
          shared_preload_libraries = [ "vchord.so" ];
        };
      };
    };

    systemd = {
      services = {
        immich-machine-learning.unitConfig = {
          ConditionPathExists = [ readinessMarker ];
          RequiresMountsFor = [ "/mnt/bulk" ];
        };

        immich-server = {
          after = [ "postgresql.target" ];
          requires = [ "postgresql.target" ];
          unitConfig = {
            ConditionPathExists = [ readinessMarker ];
            RequiresMountsFor = [ "/mnt/bulk" ];
          };
        };

        photos-models = {
          after = [ "network-online.target" ];
          conflicts = [
            "immich-machine-learning.service"
            "immich-server.service"
          ];
          description = "Provision the pinned photo models";
          serviceConfig = {
            ExecStart = "${provisionModels}/bin/photos-models-provision";
            Group = config.services.immich.group;
            TimeoutStartSec = "infinity";
            Type = "oneshot";
            User = config.services.immich.user;
          };
          unitConfig.RequiresMountsFor = [ "/mnt/bulk" ];
          wants = [ "network-online.target" ];
        };

        # Disabling Immich's database integration also disables its extension and schema setup.
        postgresql-setup.postStart = lib.mkAfter ''
          psql --no-psqlrc --set ON_ERROR_STOP=1 \
            --dbname ${config.services.immich.database.name} \
            --file ${config.services.immich.database.setupSQL}
        '';
      };

      tmpfiles.rules = [
        "d ${modelCache} 0700 ${config.services.immich.user} ${config.services.immich.group} -"
      ];
    };
  };
}
