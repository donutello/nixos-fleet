{
  config,
  fleet,
  inputs,
  lib,
  ...
}:

let
  inherit (lib) mkOption types;

  deploySecret = types.strMatching "@[A-Za-z0-9._-]+@";
  cfg = config.homeRouter;
  site = fleet.sites.${cfg.site};
  routerName = site.router;
  routerAddress = site.addresses.${routerName}.address;
  sitePrefix = lib.concatStringsSep "." (lib.take 2 (lib.splitString "." routerAddress));
  guestAddress = "${sitePrefix}.2.1";
  iotAddress = "${sitePrefix}.1.1";
  listDirectory = "/etc/podkop/lists";
  localListOrigin = "http://127.0.0.1:8080";

  ipv4Value =
    address: lib.foldl' (value: octet: value * 256 + lib.toInt octet) 0 (lib.splitString "." address);

  byAddress =
    a: b:
    let
      aAddress = ipv4Value a.address;
      bAddress = ipv4Value b.address;
    in
    if aAddress == bAddress then a.name < b.name else aAddress < bAddress;

  addressEntries = lib.sort (a: b: ipv4Value a.value.address < ipv4Value b.value.address) (
    lib.mapAttrsToList (name: value: { inherit name value; }) site.addresses
  );

  staticLeases = lib.filter (entry: entry.value ? mac) addressEntries;

  # A section without a name of its own still has to say its type.
  hostSections = map (entry: {
    _type = "host";
    ip = entry.value.address;
    mac = entry.value.mac;
    name = lib.toLower entry.name;
  }) staticLeases;

  additionalRecords = lib.mapAttrsToList (name: address: { inherit name address; }) cfg.dnsRecords;

  domainRecords = lib.sort byAddress (
    map (entry: {
      address = entry.value.address;
      name = lib.toLower entry.name;
    }) (lib.filter (entry: !(entry.value ? mac)) addressEntries)
    ++ additionalRecords
  );

  domainSections = map (record: {
    _type = "domain";
    ip = record.address;
    inherit (record) name;
  }) domainRecords;

  orderedPinnedLists = lib.sort (a: b: a.name < b.name) cfg.podkop.pinnedLists;

  pinnedListFiles = map (list: {
    inherit (list) base64 checksum;
    path = "${listDirectory}/${list.name}";
  }) orderedPinnedLists;

  listUrl = name: "${localListOrigin}/${name}";

  proxiedListUrls = map (list: listUrl list.name) orderedPinnedLists;

  requiredPodkopLists = [
    "discord.srs"
    "google_ai.srs"
    "hodca.srs"
    "meta.srs"
    "russia_inside.srs"
    "telegram.srs"
  ];

  missingPodkopLists = lib.filter (
    required: !(builtins.elem required (map (list: list.name) cfg.podkop.pinnedLists))
  ) requiredPodkopLists;

  directDomains = lib.unique (
    lib.sort (a: b: a < b) (
      [
        "cache.nixos-cuda.org"
        "cache.nixos.org"
        "channels.nixos.org"
      ]
      ++ cfg.podkop.directDomains
      ++ [
        fleet.agentSites.domain
        fleet.domain
      ]
    )
  );

  # The raw outbound form carries the pin; podkop's URL form silently drops it.
  outbound = builtins.toJSON {
    obfs = {
      password = cfg.podkop.obfuscationPassword;
      type = "salamander";
    };
    password = cfg.podkop.authentication;
    server = cfg.podkop.serverAddress;
    server_ports = [ "20000:50000" ];
    tag = "proxy";
    tls = {
      certificate_public_key_sha256 = [ fleet.vpn.upstreamPublicKeySha256 ];
      enabled = true;
    }
    // lib.optionalAttrs (cfg.podkop.serverName != null) { server_name = cfg.podkop.serverName; };
    type = "hysteria2";
  };

  wanSection = {
    _type = "interface";
    device = cfg.wan.device;
    ipv6 = cfg.wan.ipv6;
    peerdns = false;
    proto = cfg.wan.protocol;
  }
  // lib.optionalAttrs (cfg.wan.protocol == "pppoe") {
    password = cfg.wan.password;
    username = cfg.wan.username;
  }
  // lib.optionalAttrs (cfg.wan.accessConcentrator != null) {
    ac = cfg.wan.accessConcentrator;
  }
  // lib.optionalAttrs (cfg.wan.mru != null) { inherit (cfg.wan) mru; }
  // lib.optionalAttrs (cfg.wan.mtu != null) { inherit (cfg.wan) mtu; }
  // lib.optionalAttrs (cfg.wan.serviceName != null) {
    service = cfg.wan.serviceName;
  };

  mainWifi = radio: {
    _type = "wifi-iface";
    device = radio;
    disabled = false;
    encryption = cfg.mainWifi.encryption;
    key = cfg.mainWifi.key;
    mode = "ap";
    network = "lan";
    ssid = cfg.mainWifi.ssid;
  };

  peerSections = lib.listToAttrs (
    lib.imap1 (
      index: peer:
      lib.nameValuePair "homeEntrancePeer${toString index}" (
        {
          _type = "wireguard_homeEntrance";
          allowed_ips = peer.allowedIPs;
          public_key = peer.publicKey;
        }
        // lib.optionalAttrs (peer.description != null) { inherit (peer) description; }
        // lib.optionalAttrs (peer.endpointHost != null) { endpoint_host = peer.endpointHost; }
        // lib.optionalAttrs (peer.endpointPort != null) { endpoint_port = peer.endpointPort; }
        // lib.optionalAttrs (peer.persistentKeepalive != null) {
          persistent_keepalive = peer.persistentKeepalive;
        }
      )
    ) cfg.wireguardEntrance.peers
  );

  portRedirectSections = lib.mapAttrs (name: redirect: {
    _type = "redirect";
    dest = "lan";
    dest_ip = redirect.destinationAddress;
    dest_port = redirect.destinationPort;
    family = "ipv4";
    inherit name;
    proto = redirect.protocol;
    src = "wan";
    src_dport = redirect.sourcePort;
    target = "DNAT";
  }) cfg.portRedirects;

  iotInternetAddresses =
    if cfg.iot == null then
      [ ]
    else
      lib.sort (a: b: ipv4Value a < ipv4Value b) cfg.iot.internetAddresses;

  iotInternetSections = lib.listToAttrs (
    lib.imap0 (
      index: address:
      lib.nameValuePair "iotInternet${toString index}" {
        _type = "rule";
        dest = "wan";
        family = "ipv4";
        proto = "all";
        src = "iot";
        src_ip = address;
        target = "ACCEPT";
      }
    ) iotInternetAddresses
  );

  iotFirewallSections = lib.optionalAttrs (cfg.iot != null) (
    {
      iot = {
        _type = "zone";
        forward = "REJECT";
        input = "REJECT";
        name = "iot";
        network = [ "iot" ];
        output = "ACCEPT";
      };
      iotDhcp = {
        _type = "rule";
        dest_port = 67;
        family = "ipv4";
        proto = "udp";
        src = "iot";
        target = "ACCEPT";
      };
      iotDns = {
        _type = "rule";
        dest_port = 53;
        proto = "tcp udp";
        src = "iot";
        target = "ACCEPT";
      };
      lanIot = {
        _type = "forwarding";
        dest = "iot";
        src = "lan";
      };
    }
    // iotInternetSections
    // lib.optionalAttrs cfg.iot.reflectMdns {
      iotMdns = {
        _type = "rule";
        dest_port = 5353;
        family = "ipv4";
        proto = "udp";
        src = "iot";
        target = "ACCEPT";
      };
    }
  );

  avahiFiles = lib.optionals (cfg.iot != null && cfg.iot.reflectMdns) [
    {
      content = ''
        [server]
        allow-interfaces=br-lan,br-iot

        [reflector]
        enable-reflector=yes
        reflect-ipv=no
      '';
      path = "/etc/avahi/avahi-daemon.conf";
    }
  ];

  wakeOnLanFiles = lib.optional (cfg.wakeOnLan != null) {
    content = ''
      #!/bin/sh
      set -eu

      exec /usr/bin/etherwake -i br-lan ${cfg.wakeOnLan.mac}
    '';
    executable = true;
    path = "/usr/sbin/wake-lan-host";
  };

  syslogCommands =
    if cfg.crowdsec == null then
      [ "uci set system.@system[0].log_remote='0'" ]
    else
      [
        "uci set system.@system[0].log_remote='1'"
        "uci set system.@system[0].log_ip=${lib.escapeShellArg cfg.crowdsec.logAddress}"
        "uci set system.@system[0].log_port='${toString cfg.crowdsec.logPort}'"
        "uci set system.@system[0].log_proto='udp'"
      ];

  # The main network's sockets are one list in an unnamed section, and declaring one of those here would drop its neighbours,
  # the WAN's MAC address among them.
  iotSockets = lib.optionals (cfg.iot != null) cfg.iot.sockets;
  socketCommands = lib.optionals (cfg.sockets != [ ]) (
    [ "uci -q delete network.@device[0].ports" ]
    ++ map (socket: "uci add_list network.@device[0].ports='${socket}'") (
      lib.subtractLists iotSockets cfg.sockets
    )
  );

  guestButtonScript = ''
    #!/bin/sh

    if [ "$ACTION" != "released" ]; then
      exit 0
    fi

    exec /usr/sbin/guest-wifi on
  '';

  guestWifiScript = ''
    #!/bin/sh
    set -e

    pid_file=/tmp/guest-wifi.pid

    stop_timer() {
      if [ -f "$pid_file" ]; then
        timer_pid="$(cat "$pid_file")"
        kill "$timer_pid" 2>/dev/null || true
        rm -f "$pid_file"
      fi
    }

    disable_guest() {
      uci set wireless.guest.disabled=1
      wifi reload
      logger -t guest-wifi "Guest network off"
    }

    if [ "$#" -gt 0 ]; then
      action="$1"
    else
      action="$SSH_ORIGINAL_COMMAND"
    fi

    case "$action" in
      on)
        stop_timer
        # Leave flash untouched so a reboot returns to the committed disabled state.
        uci set wireless.guest.disabled=0
        wifi reload
        (
          sleep 86400
          /usr/sbin/guest-wifi expire
        ) </dev/null >/dev/null 2>&1 &
        echo "$!" > "$pid_file"
        logger -t guest-wifi "Guest network on for 24 hours"
        ;;
      off)
        stop_timer
        disable_guest
        ;;
      expire)
        rm -f "$pid_file"
        disable_guest
        ;;
      state)
        disabled="$(uci -q get wireless.guest.disabled || true)"
        if [ "$disabled" = "0" ]; then
          printf 'on\n'
        else
          printf 'off\n'
        fi
        ;;
      *)
        exit 64
        ;;
    esac
  '';
in
{
  imports = [ "${inputs.nuci}/nix/module-options.nix" ];

  options.homeRouter = {
    crowdsec = mkOption {
      default = null;
      type = types.nullOr (
        types.submodule {
          options = {
            apiKey = mkOption {
              type = deploySecret;
              description = "Deploy-time reference to this router's bouncer API key.";
            };
            apiUrl = mkOption {
              type = types.str;
              description = "LAPI URL reached over the site's private control link.";
            };
            logAddress = mkOption {
              type = types.str;
              description = "Log receiver address reached over the site's private control link.";
            };
            logPort = mkOption {
              default = 1514;
              type = types.port;
            };
          };
        }
      );
    };

    dnsInterfaces = mkOption {
      default = [
        "lan"
        "guest"
      ];
      type = types.nonEmptyListOf types.str;
    };

    dnsRecords = mkOption {
      default = { };
      type = types.attrsOf types.str;
      description = "Additional DNS names and their IPv4 answers, including public service names.";
    };

    guestWifi = {
      encryption = mkOption { type = types.str; };
      homeAssistantKey = mkOption {
        default = null;
        type = types.nullOr types.str;
        description = "Public key permitted only to query and switch the guest network.";
      };
      key = mkOption {
        type = deploySecret;
        description = "Deploy-time reference to the guest Wi-Fi passphrase.";
      };
      radio = mkOption { type = types.str; };
      ssid = mkOption { type = types.str; };
    };

    iot = mkOption {
      default = null;
      type = types.nullOr (
        types.submodule {
          options = {
            internetAddresses = mkOption {
              default = [ ];
              type = types.listOf types.str;
              description = "IoT IPv4 addresses individually permitted to reach the internet.";
            };
            reflectMdns = mkOption {
              default = false;
              type = types.bool;
              description = "Whether to reflect mDNS between the main and IoT networks.";
            };
            sockets = mkOption {
              default = [ ];
              example = [ "lan4" ];
              type = types.listOf (types.strMatching "lan[0-9]+");
              description = "Router sockets, by their OpenWrt names, whose wired devices belong to the IoT network. `homeRouter.sockets` has to list them too.";
            };
            wifi = mkOption {
              default = null;
              type = types.nullOr (
                types.submodule {
                  options = {
                    encryption = mkOption {
                      default = "psk2";
                      type = types.str;
                    };
                    key = mkOption {
                      type = deploySecret;
                      description = "Deploy-time reference to the IoT Wi-Fi passphrase.";
                    };
                    radio = mkOption { type = types.str; };
                    ssid = mkOption { type = types.str; };
                  };
                }
              );
              description = "The IoT network's hidden Wi-Fi, or null where its devices are wired.";
            };
          };
        }
      );
      description = "The site's isolated IoT network, or null where the site has none.";
    };

    luciPasswordHash = mkOption {
      type = deploySecret;
      description = "Deploy-time reference to the crypt-format LuCI password hash.";
    };

    mainWifi = {
      encryption = mkOption {
        default = "sae-mixed";
        type = types.str;
      };
      key = mkOption {
        type = deploySecret;
        description = "Deploy-time reference to the main Wi-Fi passphrase.";
      };
      ssid = mkOption {
        type = types.str;
        description = "The main network's name, the same on both bands.";
      };
    };

    podkop = {
      authentication = mkOption {
        type = deploySecret;
        description = "Deploy-time reference to the Hysteria2 authentication value.";
      };
      directDomains = mkOption {
        default = [ ];
        type = types.listOf types.str;
        description = "Additional domain suffixes that bypass the VPN, including tracker names.";
      };
      obfuscationPassword = mkOption {
        type = deploySecret;
        description = "Deploy-time reference to the Hysteria2 obfuscation password.";
      };
      packageFiles = mkOption {
        type = types.nonEmptyListOf (types.either types.str types.path);
        description = "Pinned podkop and LuCI-application packages for the target image.";
      };
      pinnedLists = mkOption {
        type = types.nonEmptyListOf (
          types.submodule {
            options = {
              base64 = mkOption {
                type = types.str;
                description = "Base64-encoded contents of the fetched ruleset.";
              };
              checksum = mkOption {
                type = types.str;
                description = "Checksum used by nuci to recognise an unchanged target file.";
              };
              name = mkOption { type = types.strMatching "[a-z0-9_]+\\.srs"; };
            };
          }
        );
      };
      proxiedDomains = mkOption {
        default = [ ];
        type = types.listOf types.str;
        description = "Domain suffixes that go through the VPN besides the lists.";
      };
      serverAddress = mkOption {
        type = types.str;
        description = "Public IPv4 address of the VPN exit used by this router.";
      };
      serverName = mkOption {
        default = null;
        type = types.nullOr types.str;
        description = "TLS server name, omitted when the upstream does not require one.";
      };
    };

    portRedirects = mkOption {
      default = { };
      type = types.attrsOf (
        types.submodule {
          options = {
            destinationAddress = mkOption { type = types.str; };
            destinationPort = mkOption { type = types.port; };
            protocol = mkOption {
              default = "tcp";
              type = types.enum [
                "tcp"
                "udp"
                "tcp udp"
              ];
            };
            sourcePort = mkOption { type = types.port; };
          };
        }
      );
      description = "Public IPv4 ports forwarded from WAN to fixed addresses on the main LAN.";
    };

    secretFiles = mkOption {
      type = types.nonEmptyListOf types.path;
      description = "Encrypted router secret files decrypted only by the deploying machine.";
    };

    site = mkOption { type = types.enum (lib.attrNames fleet.sites); };

    sockets = mkOption {
      default = [ ];
      example = [
        "lan2"
        "lan3"
        "lan4"
      ];
      type = types.listOf (types.strMatching "lan[0-9]+");
      description = "All of the router's LAN sockets, by their OpenWrt names, or an empty list to leave them all in the main network.";
    };

    wakeOnLan = mkOption {
      default = null;
      type = types.nullOr (
        types.submodule {
          options.mac = mkOption {
            type = types.strMatching "[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}";
          };
        }
      );
      description = "A LAN host that an admin can wake with the router's wake-lan-host command.";
    };

    wan = {
      accessConcentrator = mkOption {
        default = null;
        type = types.nullOr types.str;
      };
      device = mkOption {
        default = "wan";
        type = types.str;
      };
      ipv6 = mkOption { type = types.bool; };
      mru = mkOption {
        default = null;
        type = types.nullOr types.ints.positive;
      };
      mtu = mkOption {
        default = null;
        type = types.nullOr types.ints.positive;
      };
      password = mkOption {
        default = null;
        type = types.nullOr deploySecret;
      };
      protocol = mkOption {
        type = types.enum [
          "dhcp"
          "pppoe"
        ];
      };
      serviceName = mkOption {
        default = null;
        type = types.nullOr types.str;
      };
      username = mkOption {
        default = null;
        type = types.nullOr deploySecret;
      };
    };

    wireguardEntrance = {
      addresses = mkOption { type = types.nonEmptyListOf types.str; };
      listenPort = mkOption { type = types.port; };
      peers = mkOption {
        type = types.nonEmptyListOf (
          types.submodule {
            options = {
              allowedIPs = mkOption { type = types.nonEmptyListOf types.str; };
              description = mkOption {
                default = null;
                type = types.nullOr types.str;
              };
              endpointHost = mkOption {
                default = null;
                type = types.nullOr types.str;
              };
              endpointPort = mkOption {
                default = null;
                type = types.nullOr types.port;
              };
              persistentKeepalive = mkOption {
                default = null;
                type = types.nullOr types.ints.positive;
              };
              publicKey = mkOption { type = types.str; };
            };
          }
        );
      };
      privateKey = mkOption {
        type = deploySecret;
        description = "Deploy-time reference to the entrance's private key.";
      };
    };
  };

  config = {
    assertions = [
      {
        assertion = cfg.wan.protocol != "pppoe" || (cfg.wan.username != null && cfg.wan.password != null);
        message = "homeRouter.wan PPPoE requires deploy-time username and password references.";
      }
      {
        assertion = lib.subtractLists cfg.sockets iotSockets == [ ];
        message = "homeRouter.iot.sockets names a socket that homeRouter.sockets lacks.";
      }
      {
        assertion = builtins.match "[A-Za-z0-9+/]{43}=" fleet.vpn.upstreamPublicKeySha256 != null;
        message = "fleet.vpn.upstreamPublicKeySha256 must be a SHA-256 hash in base64.";
      }
      {
        assertion = missingPodkopLists == [ ];
        message = "homeRouter.podkop.pinnedLists lacks: ${lib.concatStringsSep ", " missingPodkopLists}";
      }
    ];

    # Their settings are files, which nothing watches; uhttpd serves podkop its lists, so it comes first.
    router.deploy.restart = [
      "uhttpd"
    ]
    ++ lib.optional (cfg.iot != null && cfg.iot.reflectMdns) "avahi-daemon"
    ++ [ "podkop" ];

    uci = {
      files = lib.sort (a: b: a.path < b.path) (
        pinnedListFiles
        ++ avahiFiles
        ++ wakeOnLanFiles
        ++ [
          {
            content = guestButtonScript;
            executable = true;
            path = "/etc/rc.button/BTN_9";
          }
          {
            content = guestWifiScript;
            executable = true;
            path = "/usr/sbin/guest-wifi";
          }
        ]
      );

      packageManager = "apk";

      # podkop comes from its own release artifacts, not the OpenWrt package feeds.
      packageSources.localPackages = cfg.podkop.packageFiles;

      # A freshly flashed router has no internet until it is deployed, so the image brings all that a deployment needs.
      packages = [
        # The web interface, with HTTPS.
        "luci-ssl"
        # The entrance for phones.
        "luci-proto-wireguard"
        "wireguard-tools"
        # What podkop depends on.
        "bind-dig"
        "coreutils-base64"
        "curl"
        "jq"
        "kmod-nft-tproxy"
        "sing-box"
      ]
      ++ lib.optional (cfg.iot != null && cfg.iot.reflectMdns) "avahi-dbus-daemon"
      ++ lib.optional (cfg.crowdsec != null) "crowdsec-firewall-bouncer"
      ++ lib.optional (cfg.wakeOnLan != null) "etherwake";

      # podkop's start fetches its lists and takes a while.
      watchdogTimeout = lib.mkDefault 180;

      # A listener list is cleared before its replacement is added; the other edits are independent.
      rawUci = [
        # A clean image ships with both radios off.
        "uci set wireless.radio0.disabled='0'"
        "uci set wireless.radio1.disabled='0'"
        "uci set wireless.radio0.country='RU'"
        "uci set wireless.radio1.country='RU'"
        "uci set uhttpd.main.redirect_https='1'"
        "uci -q delete uhttpd.main.listen_http"
        "uci add_list uhttpd.main.listen_http='${routerAddress}:80'"
        "uci -q delete uhttpd.main.listen_https"
        "uci add_list uhttpd.main.listen_https='${routerAddress}:443'"
      ]
      # The image asks for IPv6 on its own; where the site has none, none may slip past the VPN.
      ++ lib.optional (!cfg.wan.ipv6) "uci set network.wan6.disabled='1'"
      ++ syslogCommands
      ++ socketCommands;

      secrets.sops.files = cfg.secretFiles;

      settings =
        lib.optionalAttrs (cfg.crowdsec != null) {
          crowdsec.bouncer = {
            _type = "bouncer";
            api_key = cfg.crowdsec.apiKey;
            api_url = cfg.crowdsec.apiUrl;
            deny_action = "drop";
            deny_log = false;
            enabled = true;
            filter_forward = true;
            filter_input = true;
            interface = [ "wan" ] ++ lib.optional (cfg.wan.protocol == "pppoe") "pppoe-wan";
            ipv4 = true;
            ipv6 = true;
            update_frequency = "10s";
          };
        }
        // {
          dhcp = {
            dnsmasq = [
              {
                _type = "dnsmasq";
                authoritative = true;
                cachesize = 1000;
                ednspacket_max = 1232;
                expandhosts = true;
                interface = lib.unique (cfg.dnsInterfaces ++ lib.optional (cfg.iot != null) "iot");
                leasefile = "/tmp/dhcp.leases";
                localservice = true;
                nonwildcard = true;
                noresolv = true;
                readethers = true;
                # Local answers may be private addresses even for publicly visible names.
                rebind_domain = [
                  fleet.agentSites.domain
                  fleet.domain
                ];
                rebind_localhost = true;
                rebind_protection = true;
                server = [ "77.88.8.8" ];
              }
            ];
            domain = domainSections;
            guest = {
              _type = "dhcp";
              interface = "guest";
              limit = 127;
              start = 128;
            };
            lan = {
              _type = "dhcp";
              interface = "lan";
              limit = 127;
              start = 128;
            };
            odhcpd = {
              _type = "odhcpd";
              hostsdir = "/tmp/hosts";
              leasetrigger = "/usr/sbin/odhcpd-update";
            };
            wan = {
              _type = "dhcp";
              ignore = true;
              interface = "wan";
            };
          }
          # An empty list has no type to go by, so a home without fixed addresses leaves the section out.
          // lib.optionalAttrs (hostSections != [ ]) { host = hostSections; }
          // lib.optionalAttrs (cfg.iot != null) {
            iot = {
              _type = "dhcp";
              interface = "iot";
              limit = 127;
              start = 128;
            };
          };

          dropbear.main = {
            _type = "dropbear";
            Interface = "lan";
            PasswordAuth = false;
            Port = 22;
            RootPasswordAuth = false;
          };

          firewall = {
            guest = {
              _type = "zone";
              forward = "REJECT";
              input = "REJECT";
              name = "guest";
              network = [ "guest" ];
              output = "ACCEPT";
            };
            guestDhcp = {
              _type = "rule";
              dest_port = 67;
              family = "ipv4";
              proto = "udp";
              src = "guest";
              target = "ACCEPT";
            };
            guestDns = {
              _type = "rule";
              dest_port = 53;
              proto = "tcp udp";
              src = "guest";
              target = "ACCEPT";
            };
            guestInternet = {
              _type = "forwarding";
              dest = "wan";
              src = "guest";
            };
            homeEntrance = {
              _type = "zone";
              forward = "REJECT";
              input = "REJECT";
              name = "home_entrance";
              network = [ "homeEntrance" ];
              output = "ACCEPT";
            };
            homeEntranceLan = {
              _type = "forwarding";
              dest = "lan";
              src = "home_entrance";
            };
            homeEntranceWan = {
              _type = "rule";
              dest_port = cfg.wireguardEntrance.listenPort;
              proto = "udp";
              src = "wan";
              target = "ACCEPT";
            };
          }
          // iotFirewallSections
          // portRedirectSections;

          network = {
            guest = {
              _type = "interface";
              ipaddr = guestAddress;
              netmask = "255.255.255.0";
              proto = "static";
            };
            homeEntrance = {
              _type = "interface";
              inherit (cfg.wireguardEntrance) addresses;
              listen_port = cfg.wireguardEntrance.listenPort;
              private_key = cfg.wireguardEntrance.privateKey;
              proto = "wireguard";
            };
            lan = {
              _type = "interface";
              device = "br-lan";
              ipaddr = routerAddress;
              netmask = "255.255.255.0";
              proto = "static";
            };
            wan = wanSection;
          }
          // lib.optionalAttrs (cfg.iot != null) {
            iot = {
              _type = "interface";
              device = "br-iot";
              ipaddr = iotAddress;
              netmask = "255.255.255.0";
              proto = "static";
            };
            iotBridge = {
              _type = "device";
              name = "br-iot";
              type = "bridge";
            }
            // lib.optionalAttrs (cfg.iot.sockets != [ ]) {
              ports = cfg.iot.sockets;
            };
          }
          // peerSections;

          podkop = {
            direct = {
              _type = "section";
              connection_type = "exclusion";
              user_domain_list_type = "dynamic";
              user_domains = directDomains;
            };
            main = {
              _type = "section";
              connection_type = "proxy";
              enable_udp_over_tcp = false;
              outbound_json = outbound;
              proxy_config_type = "outbound";
              remote_domain_lists = proxiedListUrls;
              user_domain_list_type = "dynamic";
              user_domains = cfg.podkop.proxiedDomains;
            };
            settings = {
              _type = "settings";
              bootstrap_dns_server = "77.88.8.8";
              # These settings replace the package's own, and without this path or the interval podkop doesn't start.
              config_path = "/etc/sing-box/config.json";
              dns_server = "77.88.8.8";
              dns_type = "udp";
              enable_yacd = true;
              enable_yacd_wan_access = false;
              service_listen_address = routerAddress;
              update_interval = "1d";
            };
          };

          rpcd.login = [
            {
              _type = "login";
              password = cfg.luciPasswordHash;
              read = [ "*" ];
              username = "root";
              write = [ "*" ];
            }
          ];

          system.ntp = {
            _type = "timeserver";
            enable_server = false;
            enabled = true;
            server = [
              "0.ru.pool.ntp.org"
              "1.ru.pool.ntp.org"
              "2.ru.pool.ntp.org"
              "3.ru.pool.ntp.org"
            ];
          };

          # podkop reads binary rulesets only from URLs; loopback keeps the pinned copies offline.
          uhttpd.podkop = {
            _type = "uhttpd";
            home = listDirectory;
            listen_http = [ "127.0.0.1:8080" ];
            redirect_https = false;
          };

          wireless = {
            # OpenWrt's own names for each band's first network, so these replace the image's open ones.
            default_radio0 = mainWifi "radio0";
            default_radio1 = mainWifi "radio1";

            guest = {
              _type = "wifi-iface";
              device = cfg.guestWifi.radio;
              disabled = true;
              encryption = cfg.guestWifi.encryption;
              isolate = true;
              key = cfg.guestWifi.key;
              mode = "ap";
              network = "guest";
              ssid = cfg.guestWifi.ssid;
            };
          }
          // lib.optionalAttrs (cfg.iot != null && cfg.iot.wifi != null) {
            iot = {
              _type = "wifi-iface";
              device = cfg.iot.wifi.radio;
              encryption = cfg.iot.wifi.encryption;
              hidden = true;
              isolate = true;
              key = cfg.iot.wifi.key;
              mode = "ap";
              network = "iot";
              ssid = cfg.iot.wifi.ssid;
            };
          };
        };

      # Home Assistant's key has a forced command and no other SSH abilities.
      sshKeys =
        map (person: fleet.people.${person}.fleetKey) fleet.admins
        ++ lib.optional (
          cfg.guestWifi.homeAssistantKey != null
        ) "restrict,command=\"/usr/sbin/guest-wifi\" ${cfg.guestWifi.homeAssistantKey}";
    };
  };
}
