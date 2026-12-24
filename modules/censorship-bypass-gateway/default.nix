{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.vpn;

  port = 51867;
  shapePort = 1081;
  cdnPort = 1080;
  markBase = 69632;
  clashApi = "127.0.0.1:9090";
  stateDirectory = "/var/lib/vpn-usage";
  containerInterface = "ve-vpn-cdn";

  adminConfigs = lib.concatMap (person: [
    "${person}-1"
    "${person}-2"
  ]) fleet.admins;
  hysteriaExemptions = [ "proxy" ] ++ adminConfigs;

  privateV4 = [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10"
    "127.0.0.0/8"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.0.0.0/24"
    "192.168.0.0/16"
    "198.18.0.0/15"
    "224.0.0.0/3"
  ];
  privateV6 = [
    "::1/128"
    "fc00::/7"
    "fe80::/10"
    "ff00::/8"
  ];
  privateAddresses = privateV4 ++ privateV6;

  russianDomains = [
    ".ru"
  ]
  ++ lib.optional ((fleet.agentSites or { }) ? domain) fleet.agentSites.domain
  ++ [ fleet.domain ];
  directAddresses = lib.attrValues (fleet.publicAddresses or { });

  emptyAnswer = {
    action = "predefined";
    query_type = [
      "AAAA"
      "HTTPS"
      "SVCB"
    ];
    rcode = "NOERROR";
  };

  russian = {
    mode = "or";
    rules = [
      { domain_suffix = russianDomains; }
      {
        rule_set = [
          "geoip-ru"
          "geosite-ru"
        ];
      }
    ];
    type = "logical";
  };

  up =
    if cfg.route == "cdn" then
      {
        main = "cdn-out";
        stable = "cdn-out";
      }
    else
      {
        main = "hysteria-out";
        stable = "hysteria-stable";
      };

  ruleLists = [
    {
      name = "discord";
      url = "https://github.com/itdoginfo/allow-domains/releases/latest/download/discord.srs";
    }
    {
      name = "geoip-facebook";
      url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/release/sing-box/rule-set-geoip/geoip-facebook.srs";
    }
    {
      name = "geoip-ru";
      url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/release/sing-box/rule-set-geoip/geoip-ru.srs";
    }
    {
      name = "geoip-telegram";
      url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/release/sing-box/rule-set-geoip/geoip-telegram.srs";
    }
    {
      name = "geosite-ru";
      url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/release/sing-box/rule-set-geosite/geosite-category-ru.srs";
    }
    {
      name = "google-meet";
      url = "https://github.com/itdoginfo/allow-domains/releases/latest/download/google_meet.srs";
    }
  ];

  ruleSet =
    { name, url }:
    let
      pin = cfg.ruleListPins.${name};
      # The immutable store copy seeds an empty cache; later refreshes only replace sing-box's cached copy.
      initial = pkgs.fetchurl { inherit (pin) hash url; };
    in
    {
      download_detour = "direct-out";
      format = "binary";
      initial_path = "${initial}";
      tag = name;
      type = "remote";
      update_interval = "1d";
      inherit url;
    };

  peers = lib.mapAttrsToList (name: peer: {
    inherit name;
    inherit (peer) number publicKey;
    addresses = cfg.peerAddresses peer.number;
  }) cfg.peers;
  shapedPeers = lib.filter (peer: !(lib.elem peer.name cfg.exemptPeers)) peers;

  shapeMap = pkgs.writeText "vpn-shape-map.tsv" (
    lib.concatMapStrings (peer: "${toString peer.number}\t${peer.name}\n") shapedPeers
  );
  peerMap = pkgs.writeText "vpn-peer-map.json" (
    builtins.toJSON (
      lib.listToAttrs (
        lib.concatMap (
          peer:
          map (address: {
            name = lib.head (lib.splitString "/" address);
            value = peer.name;
          }) peer.addresses
        ) peers
      )
    )
  );
  peerNames = pkgs.writeText "vpn-peer-names.json" (builtins.toJSON (map (peer: peer.name) peers));
  wireguardExemptions = pkgs.writeText "vpn-wireguard-exemptions.json" (
    builtins.toJSON cfg.exemptPeers
  );
  upstreamExemptions = pkgs.writeText "vpn-upstream-exemptions.json" (
    builtins.toJSON hysteriaExemptions
  );

  probeRoutes = [
    {
      name = "cdn-out";
      port = 19091;
    }
    {
      name = "hysteria-out";
      port = 19092;
    }
    {
      name = "hysteria-stable";
      port = 19093;
    }
  ];

  cdnFields =
    if cfg.cdn.provider == "yandex" then
      {
        host = if cfg.cdn.yandexName == null then "" else cfg.cdn.yandexName;
        server = if cfg.cdn.yandexName == null then "" else cfg.cdn.yandexName;
        serverName = if cfg.cdn.yandexName == null then "" else cfg.cdn.yandexName;
      }
    else
      {
        host = if cfg.cdn.gcoreResourceName == null then "" else cfg.cdn.gcoreResourceName;
        server = "gcore.com";
        serverName = "gcore.com";
      };

  cdnConfigScript = pkgs.writeShellScript "vpn-cdn-config" ''
    set -euo pipefail
    ${lib.getExe pkgs.jq} \
      --arg host ${lib.escapeShellArg cdnFields.host} \
      --arg server ${lib.escapeShellArg cdnFields.server} \
      --arg serverName ${lib.escapeShellArg cdnFields.serverName} \
      '
        if (.outbounds | length) == 1 and .outbounds[0].tag == "cdn" then
          .outbounds[0].server = $server
          | .outbounds[0].tls.server_name = $serverName
          | .outbounds[0].transport.host = $host
        else
          error("the CDN credential must contain exactly one outbound tagged cdn")
        end
      ' /run/credentials/sing-box.service/vpn-cdn > /run/sing-box/cdn.json
    chown sing-box:sing-box /run/sing-box/cdn.json
    chmod 0400 /run/sing-box/cdn.json
    ${lib.getExe pkgs.homelab.sing-box-xhttp} check -C /run/sing-box
  '';

  probeScript = pkgs.writeShellScript "vpn-route-probe" ''
    set -u
    status=0
    ${lib.concatMapStringsSep "\n" (probe: ''
      state="$STATE_DIRECTORY/${probe.name}"
      if ${lib.getExe pkgs.curl} -fsS --max-time 30 \
        --proxy socks5h://127.0.0.1:${toString probe.port} \
        --output /dev/null ${lib.escapeShellArg cfg.probeUrl}; then
        rm -f "$state"
        /run/current-system/sw/bin/post-alert clear ${lib.escapeShellArg "vpn-route:${probe.name}"}
      else
        count=0
        if [[ -f "$state" ]]; then
          read -r count < "$state" || count=0
        fi
        count=$((count + 1))
        printf '%s\n' "$count" > "$state"
        if (( count >= 2 )); then
          /run/current-system/sw/bin/post-alert raise \
            ${lib.escapeShellArg "vpn-route:${probe.name}"} \
            ${lib.escapeShellArg "${config.networking.hostName}: VPN route ${probe.name} failed two consecutive probes"} \
            || status=1
        fi
      fi
    '') probeRoutes}
    exit "$status"
  '';

  knownHosts = pkgs.writeText "vpn-upstream-known-hosts" ''
    ${cfg.exit.address} ${cfg.exit.sshHostKey}
  '';

  allowanceCommand = pkgs.writeShellApplication {
    name = "vpn-allowance";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec ${pkgs.python3}/bin/python3 ${./usage.py} allowance \
        --state-directory ${stateDirectory} \
        --config-names ${peerNames} \
        "$@"
    '';
  };

  usageReport = pkgs.writeShellApplication {
    name = "vpn-usage-report";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec ${pkgs.python3}/bin/python3 ${./usage.py} report \
        --state-directory ${stateDirectory} \
        --ssh ${pkgs.openssh}/bin/ssh \
        --identity ${config.age.secrets.vpn-usage-ssh.path} \
        --known-hosts ${knownHosts} \
        --upstream vpn-usage@${cfg.exit.address} \
        --wireguard-exemptions ${wireguardExemptions} \
        --hysteria-exemptions ${upstreamExemptions} \
        "$@"
    '';
  };

  allowanceAlert = pkgs.writeShellApplication {
    name = "vpn-allowance-alert";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec ${pkgs.python3}/bin/python3 ${./usage.py} alert \
        --state-directory ${stateDirectory} \
        --ssh ${pkgs.openssh}/bin/ssh \
        --identity ${config.age.secrets.vpn-usage-ssh.path} \
        --known-hosts ${knownHosts} \
        --upstream vpn-usage@${cfg.exit.address} \
        --wireguard-exemptions ${wireguardExemptions} \
        --hysteria-exemptions ${upstreamExemptions} \
        --host-name ${lib.escapeShellArg config.networking.hostName} \
        --post-alert /run/current-system/sw/bin/post-alert
    '';
  };

  cdnClientSettings = {
    dns.servers = [
      {
        server = "1.1.1.1";
        tag = "doh";
        type = "https";
      }
    ];
    inbounds = [
      {
        listen = cfg.container.localAddress;
        listen_port = cdnPort;
        tag = "cdn-in";
        type = "socks";
      }
    ];
    log.level = "error";
    route = {
      default_domain_resolver = "doh";
      final = "cdn";
    };
  };

  entranceSettings = {
    dns = {
      final = "remote-dns";
      rules = [
        (emptyAnswer // { domain_suffix = russianDomains; })
        {
          action = "route";
          domain_suffix = russianDomains;
          server = "local-dns";
        }
        (emptyAnswer // { rule_set = "geosite-ru"; })
        {
          action = "route";
          rule_set = "geosite-ru";
          server = "local-dns";
        }
      ];
      servers = [
        {
          detour = up.main;
          server = "1.1.1.1";
          tag = "remote-dns";
          type = "https";
        }
        # Without a detour it goes out directly; sing-box refuses to start when a server names a plain direct outbound.
        {
          server = "77.88.8.8";
          tag = "local-dns";
          type = "https";
        }
      ];
      strategy = "prefer_ipv4";
    };
    endpoints = [
      {
        address = cfg.listenAddresses;
        listen_port = port;
        mtu = 1280;
        peers = map (peer: {
          allowed_ips = peer.addresses;
          public_key = peer.publicKey;
        }) peers;
        private_key._secret = "/run/agenix/wireguard-key";
        tag = "wg";
        type = "wireguard";
      }
    ];
    experimental = {
      cache_file.enabled = true;
      clash_api.external_controller = clashApi;
    };
    inbounds = [
      {
        listen = "127.0.0.1";
        listen_port = shapePort;
        tag = "shape-in";
        type = "socks";
      }
    ]
    ++ map (probe: {
      listen = "127.0.0.1";
      listen_port = probe.port;
      tag = "probe-${probe.name}";
      type = "socks";
    }) probeRoutes;
    log.level = "error";
    outbounds = [
      {
        tag = "direct-out";
        type = "direct";
      }
      {
        server = cfg.container.localAddress;
        server_port = cdnPort;
        tag = "cdn-out";
        type = "socks";
      }
    ]
    ++ map (peer: {
      routing_mark = markBase + peer.number;
      server = "127.0.0.1";
      server_port = shapePort;
      tag = "shape-${peer.name}";
      type = "socks";
      # UDP must share the marked TCP hop: a native SOCKS UDP relay would bypass its shaping class.
      udp_over_tcp = {
        enabled = true;
        version = 2;
      };
      version = "5";
    }) shapedPeers;
    route = {
      default_domain_resolver = "local-dns";
      final = up.main;
      rule_set = map ruleSet ruleLists;
      # Rule order is semantic: fencing precedes sniffing, and probe and peer selection precede the general routes.
      rules = [
        {
          action = "hijack-dns";
          port = 53;
        }
        {
          action = "reject";
          ip_cidr = privateAddresses;
          method = "drop";
        }
        # Direct egress is IPv4-only; an explicit refusal makes Russian IPv6 clients retry over IPv4.
        {
          action = "reject";
          ip_version = 6;
          rule_set = "geoip-ru";
        }
      ]
      ++ lib.optional (directAddresses != [ ]) {
        action = "route";
        ip_cidr = directAddresses;
        outbound = "direct-out";
      }
      ++ [
        { action = "sniff"; }
      ]
      ++ map (probe: {
        action = "route";
        inbound = "probe-${probe.name}";
        outbound = probe.name;
      }) probeRoutes
      ++ map (peer: {
        action = "route";
        mode = "and";
        outbound = "shape-${peer.name}";
        rules = [
          { source_ip_cidr = peer.addresses; }
          (russian // { invert = true; })
        ];
        type = "logical";
      }) shapedPeers
      ++ [
        # Port hopping changes the media flow's source port, so calls keep the single-port route.
        {
          action = "route";
          mode = "and";
          outbound = up.stable;
          rules = [
            {
              network = "udp";
              rule_set = [
                "geoip-telegram"
                "geoip-facebook"
                "discord"
                "google-meet"
              ];
            }
            {
              invert = true;
              port = 443;
            }
          ];
          type = "logical";
        }
        {
          action = "route";
          mode = "and";
          outbound = up.stable;
          rules = [
            {
              network = "udp";
              protocol = [
                "stun"
                "dtls"
              ];
            }
            {
              invert = true;
              rule_set = [
                "geoip-ru"
                "geosite-ru"
              ];
            }
          ];
          type = "logical";
        }
        {
          action = "route";
          ip_version = 6;
          outbound = up.main;
        }
        {
          action = "route";
          domain_suffix = russianDomains;
          outbound = "direct-out";
        }
        {
          action = "route";
          outbound = "direct-out";
          rule_set = [
            "geoip-ru"
            "geosite-ru"
          ];
        }
      ];
    };
  };

  # Stand-in outbounds let build-time validation cover every non-secret route without putting credentials in the store.
  sample =
    pkgs.runCommand "vpn-config-sample"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.wireguard-tools
        ];
        entrance = builtins.toJSON entranceSettings;
        cdnClient = builtins.toJSON cdnClientSettings;
        passAsFile = [
          "entrance"
          "cdnClient"
        ];
      }
      ''
        key=$(wg genkey)
        jq --arg key "$key" '
          .endpoints |= map(.private_key = $key)
          | .outbounds += [
              {tag: "hysteria-out", type: "direct"},
              {tag: "hysteria-stable", type: "direct"}
            ]
        ' "$entrancePath" > entrance.json
        ${lib.getExe pkgs.sing-box} check -c entrance.json

        jq '.outbounds = [{tag: "cdn", type: "direct"}]' \
          "$cdnClientPath" > cdn.json
        ${lib.getExe pkgs.homelab.sing-box-xhttp} check -c cdn.json

        jq -n \
          --slurpfile entrance <(jq 'del(.endpoints[].private_key)' entrance.json) \
          --slurpfile cdnClient cdn.json \
          '{entrance: $entrance[0], cdnClient: $cdnClient[0]}' > "$out"
      '';
in
{
  imports = [ ../matrix-alerts ];

  options.homelab.vpn = {
    cdn = {
      gcoreResourceName = lib.mkOption {
        default = null;
        description = "Gcore's private resource label, required when it is the selected CDN.";
        type = lib.types.nullOr lib.types.str;
      };
      provider = lib.mkOption {
        default = "yandex";
        description = "The CDN carrying the XHTTP route; Yandex remains selected until its switch-day checks fail.";
        type = lib.types.enum [
          "gcore"
          "yandex"
        ];
      };
      yandexName = lib.mkOption {
        default = null;
        description = "The public DNS name of the Yandex Cloud CDN resource.";
        type = lib.types.nullOr lib.types.str;
      };
    };

    container = {
      hostAddress = lib.mkOption {
        description = "The host's address on the CDN client's private container link.";
        type = lib.types.str;
      };
      localAddress = lib.mkOption {
        description = "The CDN client's address on its private container link.";
        type = lib.types.str;
      };
    };

    exemptPeers = lib.mkOption {
      default = adminConfigs;
      description = "Complete WireGuard config names whose traffic abroad is never slowed, including configs carrying a fleet machine's traffic.";
      type = lib.types.listOf lib.types.str;
    };

    exit = {
      address = lib.mkOption {
        description = "The VPN exit's public address, used for its forced-command usage read.";
        type = lib.types.str;
      };
      sshHostKey = lib.mkOption {
        description = "The VPN exit's SSH host public key, pinned for usage reads.";
        type = lib.types.str;
      };
    };

    listenAddresses = lib.mkOption {
      description = "The WireGuard endpoint's own addresses with their prefix lengths.";
      type = lib.types.listOf lib.types.str;
    };

    outputs.sample = lib.mkOption {
      readOnly = true;
      type = lib.types.path;
      description = "The entrance and CDN-client configurations rendered with non-secret values and checked by their respective sing-box builds.";
    };

    peerAddresses = lib.mkOption {
      description = "Derive a peer's allowed addresses, with prefix lengths, from its numeric identifier.";
      type = lib.types.functionTo (lib.types.listOf lib.types.str);
    };

    peers = lib.mkOption {
      default = { };
      description = "Retained WireGuard configs by complete <person>-<number> name.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            number = lib.mkOption {
              description = "The unique numeric identifier used for addressing and shaping.";
              type = lib.types.int;
            };
            publicKey = lib.mkOption {
              description = "The config's WireGuard public key.";
              type = lib.types.str;
            };
          };
        }
      );
    };

    probeUrl = lib.mkOption {
      description = "A foreign HTTPS page fetched through every route by the health probe.";
      type = lib.types.str;
    };

    route = lib.mkOption {
      default = "hysteria";
      description = "The everyday foreign route, or the CDN route while port hopping is blocked.";
      type = lib.types.enum [
        "cdn"
        "hysteria"
      ];
    };

    ruleListPins = lib.mkOption {
      description = "An immutable URL and fixed-output hash for each rule list's store seed.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            hash = lib.mkOption {
              description = "The seed file's fixed-output SRI hash.";
              type = lib.types.str;
            };
            url = lib.mkOption {
              description = "An immutable URL for exactly the hashed seed file: a release's tag or a commit, never a branch or the latest release.";
              type = lib.types.addCheck lib.types.str (
                url: !(lib.hasInfix "/releases/latest/" url || lib.hasInfix "/release/" url)
              );
            };
          };
        }
      );
    };
  };

  config = {
    assertions = [
      {
        assertion = cfg.cdn.provider != "gcore" || cfg.cdn.gcoreResourceName != null;
        message = "homelab.vpn.cdn.gcoreResourceName is required when Gcore is selected.";
      }
      {
        assertion = cfg.cdn.provider != "yandex" || cfg.cdn.yandexName != null;
        message = "homelab.vpn.cdn.yandexName is required when Yandex is selected.";
      }
      {
        assertion = cfg.listenAddresses != [ ];
        message = "The VPN's WireGuard endpoint needs at least one listen address.";
      }
      {
        assertion = lib.all (peer: peer.number > 0 && peer.number < 4096) peers;
        message = "VPN peer numbers must be between 1 and 4095 for the shaping classes.";
      }
      {
        assertion = lib.all (peer: peer.addresses != [ ]) peers;
        message = "Every VPN peer needs at least one derived address.";
      }
      {
        assertion = lib.all (peer: builtins.match "[a-z0-9]+-[0-9]+" peer.name != null) peers;
        message = "Every VPN config name must have the <person>-<number> form.";
      }
      {
        assertion = lib.length (lib.unique (map (peer: peer.number) peers)) == lib.length peers;
        message = "VPN peer numbers must be unique.";
      }
      {
        assertion = lib.all (name: cfg.ruleListPins ? ${name}) (map (list: list.name) ruleLists);
        message = "Every VPN rule list needs an immutable store-seed pin.";
      }
    ];

    age.secrets =
      lib.genAttrs
        [
          "vpn-cdn"
          "vpn-upstream"
          "vpn-usage-ssh"
          "wireguard-key"
        ]
        (name: {
          file = secrets + "/${config.networking.hostName}/${name}.age";
        });

    # The confined client needs forwarded and translated egress, but no access to host services other than DNS.
    boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkDefault true;

    containers.vpn-cdn = {
      autoStart = true;
      config = {
        networking.firewall.allowedTCPPorts = [ cdnPort ];
        services.sing-box = {
          enable = true;
          package = pkgs.homelab.sing-box-xhttp;
          settings = cdnClientSettings;
        };
        system.stateVersion = config.system.stateVersion;
        systemd.services.sing-box.serviceConfig = {
          ExecStartPre = lib.mkAfter [ "+${cdnConfigScript}" ];
          LoadCredential = [ "vpn-cdn" ];
          Restart = "always";
          UMask = "0077";
        };
      };
      extraFlags = [
        "--private-users-ownership=auto"
        "--load-credential=vpn-cdn:${config.age.secrets.vpn-cdn.path}"
      ];
      hostAddress = cfg.container.hostAddress;
      localAddress = cfg.container.localAddress;
      privateNetwork = true;
      privateUsers = "pick";
    };

    environment.systemPackages = [
      allowanceCommand
      usageReport
    ];

    homelab.vpn.outputs.sample = sample;

    networking.firewall.allowedUDPPorts = [ port ];
    networking.nftables = {
      preCheckRuleset = "sed -i 's/skuid sing-box/skuid root/' ruleset.conf";
      tables = {
        sing-box-fence = {
          content = ''
            chain output {
              type filter hook output priority filter; policy accept;
              meta skuid sing-box ct state new ip daddr ${cfg.container.localAddress} tcp dport ${toString cdnPort} accept
              meta skuid sing-box ip daddr 127.0.0.1 meta l4proto { tcp, udp } th dport ${toString shapePort} accept
              ct state new ip daddr ${cfg.container.localAddress} tcp dport ${toString cdnPort} drop
              ct state new ip daddr 127.0.0.1 meta l4proto { tcp, udp } th dport ${toString shapePort} drop
              meta skuid sing-box ct state new ip daddr { ${lib.concatStringsSep ", " privateV4} } drop
              meta skuid sing-box ct state new ip6 daddr { ${lib.concatStringsSep ", " privateV6} } drop
            }
          '';
          family = "inet";
        };
        vpn-cdn-net = {
          content = ''
            chain input {
              type filter hook input priority filter; policy accept;
              iifname ${containerInterface} ct state established,related accept
              iifname ${containerInterface} meta l4proto { tcp, udp } th dport 53 accept
              iifname ${containerInterface} drop
            }
            chain forward {
              type filter hook forward priority filter; policy accept;
              ip daddr ${cfg.container.localAddress} tcp dport ${toString cdnPort} drop
            }
            chain postrouting {
              type nat hook postrouting priority srcnat; policy accept;
              ip saddr ${cfg.container.localAddress} oifname lan0 masquerade
            }
          '';
          family = "inet";
        };
        vpn-shape = {
          content = ''
            chain output {
              type route hook output priority mangle; policy accept;
              meta mark & 0xfffff000 == 0x11000 ct mark set meta mark
              ct direction reply ct mark & 0xfffff000 == 0x11000 meta mark set ct mark ^ 0x3000
            }
          '';
          family = "inet";
        };
      };
    };

    services.sing-box = {
      enable = true;
      settings = entranceSettings;
    };

    systemd.services = {
      "container@vpn-cdn".restartTriggers = [
        config.age.secrets.vpn-cdn.file
        cdnFields.host
        cdnFields.server
      ];
      sing-box = {
        after = [ "container@vpn-cdn.service" ];
        restartTriggers = [
          config.age.secrets.vpn-upstream.file
          config.age.secrets.wireguard-key.file
        ];
        serviceConfig = {
          ExecStartPre = lib.mkAfter [
            "+${pkgs.coreutils}/bin/install -m 0400 -o sing-box -g sing-box ${config.age.secrets.vpn-upstream.path} /run/sing-box/upstream.json"
            "+${pkgs.sing-box}/bin/sing-box check -C /run/sing-box"
          ];
          Restart = "always";
        };
        wants = [ "container@vpn-cdn.service" ];
      };
      vpn-allowance-alert = {
        description = "Post each VPN config's first allowance reduction of the month";
        serviceConfig = {
          ExecStart = "${allowanceAlert}/bin/vpn-allowance-alert";
          Type = "oneshot";
        };
      };
      vpn-route-probe = {
        after = [ "sing-box.service" ];
        description = "Check every VPN route and alert after two failures";
        serviceConfig = {
          ExecStart = probeScript;
          StateDirectory = "vpn-route-probe";
          Type = "oneshot";
        };
        wants = [ "sing-box.service" ];
      };
      vpn-shaping = {
        before = [ "sing-box.service" ];
        description = "Create per-config shaping classes for VPN traffic abroad";
        path = [ pkgs.iproute2 ];
        script = ''
          # htb can't be replaced by itself, so what the last run left goes first.
          tc qdisc del dev lo root 2>/dev/null || true
          tc qdisc add dev lo root handle 1: htb default 1
          tc class replace dev lo parent 1: classid 1:1 htb rate 100gbit quantum 65536
          while read -r n _; do
            for base in 4096 8192; do
              id=$(printf %x $((base + n)))
              tc class replace dev lo parent 1: classid 1:$id htb rate 100gbit burst 256k cburst 256k quantum 65536
              tc qdisc replace dev lo parent 1:$id fq_codel
            done
          done < ${shapeMap}
          # Handleless cls_fw interprets 0x11000+n directly as class 1:1nnn.
          tc filter del dev lo parent 1: 2>/dev/null || true
          tc filter add dev lo parent 1: protocol all prio 1 fw
        '';
        serviceConfig = {
          RemainAfterExit = true;
          Type = "oneshot";
        };
        wantedBy = [ "multi-user.target" ];
      };
      vpn-usage = {
        after = [
          "sing-box.service"
          "vpn-shaping.service"
        ];
        description = "Record per-config VPN traffic and enforce monthly allowances";
        serviceConfig = {
          AmbientCapabilities = [ "CAP_NET_ADMIN" ];
          CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
          DynamicUser = true;
          ExecStart = "${pkgs.python3}/bin/python3 ${./usage.py} collect --api http://${clashApi}/connections --state-directory ${stateDirectory} --peer-map ${peerMap} --shape-map ${shapeMap} --tc ${pkgs.iproute2}/bin/tc";
          Restart = "always";
          RestartSec = 30;
          StateDirectory = "vpn-usage";
        };
        wantedBy = [ "multi-user.target" ];
        wants = [ "vpn-shaping.service" ];
      };
    };

    systemd.timers = {
      vpn-allowance-alert = {
        timerConfig = {
          OnBootSec = "1min";
          OnUnitInactiveSec = "1min";
        };
        wantedBy = [ "timers.target" ];
      };
      vpn-route-probe = {
        timerConfig = {
          OnBootSec = "1min";
          OnUnitInactiveSec = "5min";
        };
        wantedBy = [ "timers.target" ];
      };
    };
  };
}
