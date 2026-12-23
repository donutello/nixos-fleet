{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  port = 20000;
  cdnPort = 443;
  statsApi = "127.0.0.1:10085";
  wan = "lan0";
  markBase = 69632;
  stateDirectory = "/var/lib/vpn-exit-usage";
  rendered = "/run/vpn-exit/config.json";
  shapeMap = "/run/vpn-exit/shape-map.tsv";
  secretNames = [
    "cdn-path"
    "cdn-user"
    "hysteria-key"
    "hysteria-obfs"
    "hysteria-user"
    "warp-key"
  ];
  secret = name: config.age.secrets.${name}.path;
  yandexSource = config.vpnExit.yandexEdgeSource;

  # Household gateways and the fleet's own upstream carry traffic for more than one config holder.
  exemptions = [
    "proxy"
  ]
  ++ lib.concatMap (person: [
    "${person}-1"
    "${person}-2"
  ]) fleet.admins;

  warp = {
    inherit (config.vpnExit.warp) addresses peerPublicKey;
    peer = "2606:4700:d0::a29f:c001";
    port = 2408;
  };

  certificates = [
    {
      certificate = lib.splitString "\n" (
        lib.removeSuffix "\n" (builtins.readFile config.vpnExit.certificate)
      );
      key = [ ];
    }
  ];

  # Replacing a decoy destination with the name found in TLS or HTTP sends disguised flows to the decoy.
  sniffing = {
    enabled = true;
    routeOnly = true;
    destOverride = [
      "http"
      "tls"
      "quic"
    ];
  };

  template = pkgs.writeText "vpn-exit-template.json" (
    builtins.toJSON {
      log.loglevel = "warning";
      stats = { };
      api = {
        tag = "api";
        listen = statsApi;
        services = [ "StatsService" ];
      };
      policy.levels."0" = {
        statsUserUplink = true;
        statsUserDownlink = true;
      };
      inbounds = [
        {
          tag = "hysteria-in";
          listen = "::";
          inherit port;
          protocol = "hysteria";
          settings = {
            version = 2;
            users = [ ];
          };
          streamSettings = {
            method = "hysteria";
            hysteriaSettings.version = 2;
            security = "tls";
            tlsSettings = {
              alpn = [ "h3" ];
              inherit certificates;
            };
            # Gecko is salamander with packetSize, capped at 2,048 bytes; adopt it on both ends only after a loss and speed test.
            finalmask.udp = [
              {
                type = "salamander";
                settings.password = "";
              }
            ];
            # apernet/quic-go keeps some streams Xray has closed and never hands their credit back, so the default
            # 1,024 per connection jams a busy gateway's link within days; 2^60 is sing-box's own server limit.
            finalmask.quicParams.maxIncomingStreams = 1152921504606846976;
          };
          inherit sniffing;
        }
        {
          tag = "cdn-in";
          listen = "::";
          port = cdnPort;
          protocol = "vless";
          settings = {
            users = [ ];
            decryption = "none";
          };
          streamSettings = {
            method = "xhttp";
            xhttpSettings = {
              path = "";
              mode = "auto";
            };
            security = "tls";
            tlsSettings = { inherit certificates; };
          };
          inherit sniffing;
        }
      ];
      outbounds = [
        {
          tag = "direct";
          protocol = "freedom";
        }
        {
          tag = "warp-out";
          protocol = "wireguard";
          settings = {
            secretKey = "";
            address = warp.addresses;
            mtu = 1280;
            # This account completes no handshake through kernel TUN; Xray's own network stack does.
            noKernelTun = true;
            peers = [
              {
                publicKey = warp.peerPublicKey;
                # Paths that discard idle WireGuard state otherwise stall the tunnel.
                keepAlive = 25;
                endpoint = "[${warp.peer}]:${toString warp.port}";
                allowedIPs = [
                  "0.0.0.0/0"
                  "::/0"
                ];
              }
            ];
          };
        }
      ];
      routing.rules = [ ];
    }
  );

  shapedUsers = ''
    (($users[0] + $cdn[0]) | map(.name) | unique | map(select(. as $n | $exempt | index($n) | not)) | to_entries)
  '';

  readEdges =
    file:
    lib.filter (line: line != "" && !lib.hasPrefix "#" line) (
      lib.splitString "\n" (builtins.readFile file)
    );
  gcoreEdges = readEdges ./cdn-edges-gcore.txt;
  yandexEdges = readEdges ./cdn-edges-yandex.txt;

  allowanceCommand = pkgs.writeShellApplication {
    name = "vpn-allowance";
    runtimeInputs = [
      pkgs.jq
      pkgs.python3
    ];
    text = ''
      exec python3 ${../censorship-bypass-gateway/usage.py} allowance \
        --state-directory ${stateDirectory} \
        --config-names <(jq --raw-input --slurp 'split("\n") | map(select(. != "") | split("\t")[1])' ${shapeMap}) \
        "$@"
    '';
  };

  readUsage = pkgs.writeShellScript "vpn-usage-read" ''
    if [[ $SSH_ORIGINAL_COMMAND == allowance ]]; then
      exec ${pkgs.coreutils}/bin/cat ${stateDirectory}/allowance.tsv
    fi
    if [[ $SSH_ORIGINAL_COMMAND =~ ^[0-9]{4}-[0-9]{2}$ ]]; then
      exec ${pkgs.coreutils}/bin/cat -- ${stateDirectory}/"$SSH_ORIGINAL_COMMAND".tsv
    fi
    exit 1
  '';
in
{
  options.vpnExit = {
    certificate = lib.mkOption {
      type = lib.types.path;
      description = "The public self-signed Hysteria2 certificate whose SHA-256 fingerprint clients pin.";
    };
    warp = {
      addresses = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        description = "The IPv4 and IPv6 addresses assigned to this host's WARP registration.";
      };
      peerPublicKey = lib.mkOption {
        type = lib.types.str;
        description = "The public key of the WARP peer used by this registration.";
      };
    };
    yandexEdgeSource = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "URL of Yandex Cloud CDN's JSON edge list, enabled after its schema and the committed boot ranges are verified.";
    };
  };

  config = {
    age.secrets = lib.genAttrs secretNames (name: {
      file = secrets + "/${config.networking.hostName}/${name}.age";
    });

    environment.systemPackages = [ allowanceCommand ];

    boot = {
      # Its table's size can only be set once the module is there.
      kernelModules = [ "nf_conntrack" ];
      kernel.sysctl = {
        # An unattended rented machine returns to its bootloader after a kernel panic.
        "kernel.panic" = 10;
        # Keep these hop-band buffers only if an A/B test with and without them shows a throughput or loss benefit.
        "net.core.netdev_max_backlog" = 4096;
        "net.core.rmem_default" = 2097152;
        "net.core.rmem_max" = 16777216;
        "net.core.wmem_default" = 2097152;
        "net.core.wmem_max" = 16777216;
        # Every port hop is another flow, while the default table sized for a small host fills during normal use.
        "net.netfilter.nf_conntrack_max" = 65536;
      };
    };

    networking = {
      firewall = {
        allowedTCPPorts = [ cdnPort ];
        allowedUDPPortRanges = [
          {
            from = port;
            to = 50000;
          }
        ];
      };
      nftables.tables = {
        hysteria-hop = {
          family = "inet";
          content = ''
            chain prerouting {
              type nat hook prerouting priority dstnat; policy accept;
              udp dport ${toString (port + 1)}-50000 redirect to :${toString port}
            }
          '';
        };
        vpn-exit-cdn = {
          family = "inet";
          content = ''
            set gcore {
              type ipv4_addr; flags interval; auto-merge
              elements = { ${lib.concatStringsSep ", " gcoreEdges} }
            }
            set yandex {
              type ipv4_addr; flags interval; auto-merge
              ${lib.optionalString (
                yandexEdges != [ ]
              ) "elements = { ${lib.concatStringsSep ", " yandexEdges} }"}
            }
            # This runs before the general input chain, so its drops cannot be overridden by the open TCP port.
            chain input {
              type filter hook input priority filter - 1; policy accept;
              tcp dport ${toString cdnPort} ip saddr != @gcore ip saddr != @yandex drop
              tcp dport ${toString cdnPort} meta nfproto ipv6 drop
            }
          '';
        };
        vpn-exit-shape = {
          family = "inet";
          content = ''
            chain output {
              type route hook output priority mangle; policy accept;
              meta mark & 0xfffff000 == 0x11000 ct mark set meta mark
            }
          '';
        };
      };
    };

    services.xray = {
      enable = true;
      package = pkgs.xray;
      settingsFile = rendered;
    };

    systemd.services = {
      cdn-edges-gcore = {
        after = [
          "network-online.target"
          "nftables.service"
        ];
        description = "Refresh Gcore's CDN edge allowlist";
        path = with pkgs; [
          curl
          jq
          nftables
        ];
        # The flush and replacement are one nftables transaction; an invalid or empty answer changes nothing.
        script = ''
          set -euo pipefail
          curl -fsS --max-time 30 https://api.gcore.com/cdn/public-net-list \
            | jq -r '
                if (.addresses | type) != "array"
                  or (.addresses | length) == 0
                  or any(.addresses[]; type != "string")
                then error("invalid edge list")
                else
                  "flush set inet vpn-exit-cdn gcore",
                  "add element inet vpn-exit-cdn gcore { \(.addresses | join(", ")) }"
                end
              ' \
            | nft -f -
        '';
        serviceConfig.Type = "oneshot";
        wants = [ "network-online.target" ];
      };
      cdn-edges-yandex = lib.mkIf (yandexSource != null) {
        after = [
          "network-online.target"
          "nftables.service"
        ];
        description = "Refresh Yandex Cloud CDN's edge allowlist";
        path = with pkgs; [
          curl
          jq
          nftables
        ];
        # The flush and replacement are one nftables transaction; an invalid or empty answer changes nothing.
        script = ''
          set -euo pipefail
          curl -fsS --max-time 30 ${lib.escapeShellArg yandexSource} \
            | jq -r '
                if (.prefixes | type) != "array"
                  or (.prefixes | length) == 0
                  or any(.prefixes[];
                    (type != "string")
                    or (test("^([0-9.]+|[0-9A-Fa-f:]+)/[0-9]+$") | not)
                  )
                then error("invalid edge list")
                else
                  [.prefixes[] | select(test("^[0-9.]+/[0-9]+$"))] as $addresses
                  | if ($addresses | length) == 0
                    then error("invalid edge list")
                    else
                      "flush set inet vpn-exit-cdn yandex",
                      "add element inet vpn-exit-cdn yandex { \($addresses | join(", ")) }"
                    end
                end
              ' \
            | nft -f -
        '';
        serviceConfig.Type = "oneshot";
        wants = [ "network-online.target" ];
      };
      vpn-exit-config = {
        before = [ "xray.service" ];
        description = "Render and validate the VPN exit configuration";
        partOf = [ "xray.service" ];
        requiredBy = [ "xray.service" ];
        # The unit names only their paths, so a new or revoked user would wait for the next boot.
        restartTriggers = map (name: config.age.secrets.${name}.file) [
          "cdn-path"
          "cdn-user"
          "hysteria-key"
          "hysteria-obfs"
          "hysteria-user"
          "warp-key"
        ];
        script = ''
          set -euo pipefail
          ${lib.getExe pkgs.jq} \
            --slurpfile users ${secret "hysteria-user"} \
            --rawfile obfs ${secret "hysteria-obfs"} \
            --rawfile key ${secret "hysteria-key"} \
            --rawfile warp ${secret "warp-key"} \
            --slurpfile cdn ${secret "cdn-user"} \
            --rawfile path ${secret "cdn-path"} \
            --argjson exempt '${builtins.toJSON exemptions}' \
            '${shapedUsers} as $shaped
             | .inbounds[0].settings.users = ($users[0] | map({auth: .password, email: .name, level: 0}))
             | .inbounds[0].streamSettings.finalmask.udp[0].settings.password = ($obfs | rtrimstr("\n"))
             | .inbounds[].streamSettings.tlsSettings.certificates[0].key = ($key | rtrimstr("\n") | split("\n"))
             | .inbounds[1].settings.users = ($cdn[0] | map({id, email: "\(.name)-cdn", level: 0}))
             | .inbounds[1].streamSettings.xhttpSettings.path = ($path | rtrimstr("\n"))
             | .outbounds[1].settings.secretKey = ($warp | rtrimstr("\n"))
             | (.outbounds[] | select(.tag == "warp-out")) as $warpOutbound
             | .outbounds += ($shaped | map(. as $user |
                 {tag: "shape-\(.key + 1)", protocol: "freedom",
                  streamSettings: {sockopt: {mark: (${toString markBase} + .key + 1)}}},
                 ($warpOutbound
                  | .tag = "shape-warp-\($user.key + 1)"
                  | .streamSettings = {sockopt: {mark: (${toString markBase} + $user.key + 1)}})
               ))
             | .routing.rules = (
                 ($shaped | map(
                   {type: "field", domain: ["geosite:google-deepmind"],
                    user: [.value, "\(.value)-cdn"], outboundTag: "shape-warp-\(.key + 1)"},
                   {type: "field", user: [.value, "\(.value)-cdn"],
                    outboundTag: "shape-\(.key + 1)"}
                 ))
                 + [{type: "field", domain: ["geosite:google-deepmind"], outboundTag: "warp-out"}]
               )' \
            ${template} > ${rendered}
          ${lib.getExe pkgs.jq} -nr \
            --slurpfile users ${secret "hysteria-user"} \
            --slurpfile cdn ${secret "cdn-user"} \
            --argjson exempt '${builtins.toJSON exemptions}' \
            '${shapedUsers}[] | "\(.key + 1)\t\(.value)"' > ${shapeMap}
          ${lib.getExe pkgs.xray} -test -config ${rendered}
        '';
        serviceConfig = {
          RemainAfterExit = true;
          RuntimeDirectory = "vpn-exit";
          RuntimeDirectoryMode = "0700";
          RuntimeDirectoryPreserve = true;
          Type = "oneshot";
          UMask = "0077";
        };
      };
      vpn-exit-shaping = {
        after = [ "vpn-exit-config.service" ];
        before = [ "xray.service" ];
        description = "Create both-direction shaping classes for Hysteria2 configs";
        partOf = [ "xray.service" ];
        path = [ pkgs.iproute2 ];
        requiredBy = [ "xray.service" ];
        requires = [ "vpn-exit-config.service" ];
        script = ''
          set -euo pipefail
          ip link show dev ifb0 >/dev/null 2>&1 || ip link add ifb0 type ifb
          ip link set ifb0 up
          for dev in ${wan} ifb0; do
            # htb can't be replaced by itself, so what the last run left goes first.
            tc qdisc del dev $dev root 2>/dev/null || true
            tc qdisc add dev $dev root handle 1: htb default 1
            tc class replace dev $dev parent 1: classid 1:1 htb rate 10gbit quantum 65536
            while read -r n _; do
              id=$(printf %x $((4096 + n)))
              tc class replace dev $dev parent 1: classid 1:$id htb rate 10gbit burst 64k cburst 64k quantum 65536
              tc qdisc replace dev $dev parent 1:$id fq_codel
            done < ${shapeMap}
            tc filter del dev $dev parent 1: 2>/dev/null || true
            tc filter add dev $dev parent 1: protocol all prio 1 fw
          done
          # Only marked replies enter ifb0; conntrack restores each flow's mark before that decision.
          tc qdisc replace dev ${wan} ingress
          tc filter del dev ${wan} ingress 2>/dev/null || true
          tc filter add dev ${wan} ingress prio 1 protocol all matchall action connmark continue
          tc filter add dev ${wan} ingress prio 2 protocol all basic match 'meta(nf_mark mask 0xfffff000 eq 0x11000)' \
            action mirred egress redirect dev ifb0
        '';
        serviceConfig = {
          RemainAfterExit = true;
          Type = "oneshot";
        };
      };
      vpn-exit-usage = {
        after = [
          "vpn-exit-shaping.service"
          "xray.service"
        ];
        description = "Record monthly per-config usage and apply allowance rates";
        requires = [
          "vpn-exit-shaping.service"
          "xray.service"
        ];
        script = ''
          ${pkgs.python3}/bin/python3 ${./usage.py} \
            --xray ${lib.getExe pkgs.xray} \
            --api-server ${statsApi} \
            --state-directory ${stateDirectory} \
            --shape-map ${shapeMap} \
            --tc ${pkgs.iproute2}/bin/tc \
            --upload-interface ${wan} \
            --download-interface ifb0
        '';
        serviceConfig = {
          Group = "vpn-usage";
          StateDirectory = "vpn-exit-usage";
          StateDirectoryMode = "0750";
          Type = "oneshot";
          UMask = "0027";
        };
      };
      xray.serviceConfig = {
        Restart = "on-failure";
        # Exit 23 denotes a configuration error, which the pre-start validation has already rejected.
        RestartPreventExitStatus = "23";
      };
    };

    systemd.timers = {
      cdn-edges-gcore = {
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "10min";
        };
        wantedBy = [ "timers.target" ];
      };
      cdn-edges-yandex = lib.mkIf (yandexSource != null) {
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "10min";
        };
        wantedBy = [ "timers.target" ];
      };
      vpn-exit-usage = {
        timerConfig.OnCalendar = "*:0/10";
        wantedBy = [ "timers.target" ];
      };
    };

    users = {
      groups.vpn-usage = { };
      users.vpn-usage = {
        group = "vpn-usage";
        isSystemUser = true;
        openssh.authorizedKeys.keys = [
          "restrict,command=\"${readUsage}\" ${fleet.vpn.usagePublicKey}"
        ];
        useDefaultShell = true;
      };
    };
  };
}
