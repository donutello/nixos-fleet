{ modules, ... }:

{
  imports = [
    modules.config-builds
    modules.forgejo
    modules.forgejo-github-ci-runners
    modules.harmonia-cache
  ];

  homelab.projectCi = {
    cpuQuota = "800%";
    externalInterface = "lan0";
    forgejo = {
      alex.uuid = "00000000-0000-0000-0000-000000000003";
      sam.uuid = "00000000-0000-0000-0000-000000000004";
    };
    forgejoLabels = [
      # pinned: https://quay.io/repository/podman/stable?tab=tags
      "project-ci:docker://quay.io/podman/stable:latest@sha256:0000000000000000000000000000000000000000000000000000000000000001"
    ];
    hostAddress = "198.51.100.1";
    localAddress = "198.51.100.2";
    memoryMax = "16G";
  };
}
