{
  config,
  fleet,
  inputs,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.agentSites;
  containerName = "sites";
  containerRoot = "/var/lib/nixos-containers/${containerName}";
  registerFile = "${containerRoot}/var/lib/agent-sites/register/sites.json";
  runDirectory = "/run/agent-sites";
  # Not beside the map, whose folder nginx reads inside a map block.
  lanConfigFile = "/var/lib/agent-sites/lan.conf";
  sitesDomain = fleet.agentSites.domain;

  reservedNames = lib.sort lib.lessThan (
    lib.unique ((lib.attrNames config.homelab.proxy) ++ cfg.reservedNames)
  );
  reservedFile = pkgs.writeText "agent-sites-reserved.json" (builtins.toJSON reservedNames + "\n");

  noticeSecretName = person: "agent-notice-${person}";
  noticeSecretPath = person: (builtins.getAttr (noticeSecretName person) config.age.secrets).path;

  sshKey = lib.types.strMatching "(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256) [A-Za-z0-9+/=]+( .*)?";

  siteBox = pkgs.writeShellApplication {
    name = "site-box";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${./site-sync.py} box \
        --admin ${siteAdmin}/bin/site-admin \
        --domain ${lib.escapeShellArg sitesDomain} \
        --port-from ${toString cfg.portRange.from} \
        --port-to ${toString cfg.portRange.to} \
        --register /var/lib/agent-sites/register/sites.json \
        --reserved ${reservedFile} \
        "$@"
    '';
  };

  siteAdmin = pkgs.writeShellApplication {
    name = "site-admin";
    runtimeInputs = [
      pkgs.acl
      pkgs.coreutils
      pkgs.podman
      pkgs.postgresql_19
      pkgs.python3
      pkgs.shadow
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      exec python3 ${./site-sync.py} admin \
        --image-cpus ${lib.escapeShellArg cfg.imageLimits.cpus} \
        --image-memory ${lib.escapeShellArg cfg.imageLimits.memory} \
        --register /var/lib/agent-sites/register/sites.json \
        --subordinate-size ${toString cfg.subordinateRange.size} \
        --subordinate-start ${toString cfg.subordinateRange.start} \
        "$@"
    '';
  };

  # The command of a site pushed as a plain folder: an nginx of its own, which sleeps and wakes with the site.
  serveFolder = pkgs.writeShellApplication {
    name = "serve-folder";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.nginx
    ];
    text = ''
      state=$(mktemp -d)
      cat > "$state/nginx.conf" <<EOF
      daemon off;
      error_log stderr;
      pid $state/pid;
      events { }
      http {
        include ${pkgs.nginx}/conf/mime.types;
        types { text/javascript mjs; }
        default_type application/octet-stream;
        charset utf-8;
        access_log off;
        sendfile on;
        absolute_redirect off;
        client_body_temp_path $state/body;
        fastcgi_temp_path $state/fastcgi;
        proxy_temp_path $state/proxy;
        scgi_temp_path $state/scgi;
        uwsgi_temp_path $state/uwsgi;
        server {
          listen unix:$SITE_SOCKET;
          root $PWD;
          # A new push must show at once; an unchanged file still costs only a "not modified".
          add_header Cache-Control no-cache;
          location ~ /\\. { return 404; }
        }
      }
      EOF
      exec nginx -e stderr -c "$state/nginx.conf"
    '';
  };

  siteLaunch = pkgs.writeShellApplication {
    name = "site-launch";
    runtimeInputs = [
      pkgs.podman
      pkgs.python3
      # runuser: the cleanup after an image site's stop runs Podman as the site's account.
      pkgs.util-linux
    ];
    text = ''
      exec python3 ${./site-sync.py} launch \
        --register /var/lib/agent-sites/register/sites.json \
        "$@"
    '';
  };

  personalPushKeys = lib.mapAttrsToList (
    person: key:
    ''command="${siteBox}/bin/site-box --owner ${person}",no-agent-forwarding,no-port-forwarding,no-X11-forwarding ${key}''
  ) cfg.pushKeys;

  repositoryPushKeys = lib.mapAttrsToList (
    _: deploy:
    ''command="${siteBox}/bin/site-box --owner ${deploy.owner} --forge ${deploy.forge} --repository ${deploy.repository}",no-agent-forwarding,no-port-forwarding,no-X11-forwarding ${deploy.key}''
  ) cfg.deployKeys;

  noticeArguments = lib.mapAttrsToList (
    person: _: "--notice ${lib.escapeShellArg "${person}=${noticeSecretPath person}"}"
  ) fleet.people;

  syncFlags = [
    "--access-directory ${lib.escapeShellArg config.homelab.sitesLogin.accessDirectory}"
    "--container ${containerName}"
    "--domain ${lib.escapeShellArg sitesDomain}"
    "--forgejo-origin ${lib.escapeShellArg "https://git.${fleet.domain}"}"
    "--forgejo-token ${lib.escapeShellArg cfg.collaboratorTokens.forgejo}"
    "--github-token ${lib.escapeShellArg cfg.collaboratorTokens.github}"
    "--lan-file ${lib.escapeShellArg lanConfigFile}"
    "--map-file ${lib.escapeShellArg cfg.mapFile}"
    "--nginx-group ${lib.escapeShellArg config.services.nginx.group}"
    "--nginx-user ${lib.escapeShellArg config.services.nginx.user}"
  ]
  ++ noticeArguments
  ++ [
    "--port-from ${toString cfg.portRange.from}"
    "--port-to ${toString cfg.portRange.to}"
    "--provision ${lib.escapeShellArg config.homelab.sitesLogin.provisionCommand}"
    "--register ${registerFile}"
    "--reserved ${reservedFile}"
    "--state /var/lib/agent-sites/sync-state.json"
  ];

  siteSync = pkgs.writeShellApplication {
    name = "site-sync";
    runtimeInputs = [ pkgs.python3 ];
    text = ''
      exec python3 ${./site-sync.py} sync \
        ${lib.concatStringsSep " \\\n        " syncFlags}
    '';
  };
in
{
  imports = [
    ../devbox-sites-login
    ../nginx-edge
    ../restic-backup
  ];

  options.homelab.agentSites = {
    collaboratorTokens = {
      forgejo = lib.mkOption {
        description = "Path to the read-only Forgejo token used to list repository collaborators at deployment time.";
        type = lib.types.str;
      };
      github = lib.mkOption {
        description = "Path to the read-only GitHub token used to list repository collaborators at deployment time.";
        type = lib.types.str;
      };
    };
    deployKeys = lib.mkOption {
      default = { };
      description = "Public deploy keys. Each key acts as its owner, but only for sites belonging to one repository.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            forge = lib.mkOption {
              type = lib.types.enum [
                "forgejo"
                "github"
              ];
            };
            key = lib.mkOption { type = sshKey; };
            owner = lib.mkOption { type = lib.types.str; };
            repository = lib.mkOption {
              type = lib.types.strMatching "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+";
            };
          };
        }
      );
    };
    externalInterface = lib.mkOption {
      description = "The host interface on which connections to the public sites' port range arrive.";
      type = lib.types.str;
    };
    hostAddress = lib.mkOption {
      description = "The bare IPv4 address assigned to the host's sites veth interface; the container uses it as its gateway.";
      type = lib.types.str;
    };
    imageLimits = {
      cpus = lib.mkOption {
        description = "How many processors each image site may use.";
        type = lib.types.nonEmptyStr;
      };
      memory = lib.mkOption {
        description = "The memory limit of each image site, in systemd's MemoryMax= syntax.";
        type = lib.types.nonEmptyStr;
      };
    };
    localAddress = lib.mkOption {
      description = "The bare IPv4 address assigned to eth0 inside the sites container.";
      type = lib.types.str;
    };
    pushKeys = lib.mkOption {
      default = { };
      description = "Each devbox's public SSH key, keyed by its owner. A forced command supplies the owner independently of anything the client sends.";
      type = lib.types.attrsOf sshKey;
    };
    reservedNames = lib.mkOption {
      default = [ ];
      description = ''
        Service labels under fleet.domain that agents may not take, beyond those declared in this host's homelab.proxy.
        Include labels used by other hosts; the importing host's own proxy labels are added automatically.
      '';
      type = lib.types.listOf (lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*");
    };
    subordinateRange = {
      size = lib.mkOption {
        description = "The allocation size of container-local subordinate IDs for each image site; the whole range must fit within the container's user-namespace window.";
        type = lib.types.ints.positive;
      };
      start = lib.mkOption {
        description = "The first container-local subordinate ID; the whole range must fit within the container's user-namespace window.";
        type = lib.types.ints.unsigned;
      };
    };
  };

  config = {
    age.secrets = lib.mapAttrs' (
      person: _:
      lib.nameValuePair (noticeSecretName person) {
        file = secrets + "/${config.networking.hostName}/${noticeSecretName person}.age";
        group = "root";
        mode = "0400";
        owner = "root";
      }
    ) fleet.people;

    assertions = [
      {
        assertion = config.networking.hostName == fleet.agentSites.host;
        message = "The sites container must run on the fleet's agent-sites host.";
      }
      {
        assertion = lib.all (
          person: builtins.hasAttr person fleet.people && builtins.match "[a-z0-9][a-z0-9_-]*" person != null
        ) (lib.attrNames cfg.pushKeys);
        message = "Every sites push key must belong to a person in fleet.people with a valid account name.";
      }
      {
        assertion = lib.all (deploy: builtins.hasAttr deploy.owner fleet.people) (
          lib.attrValues cfg.deployKeys
        );
        message = "Every repository deploy key must belong to a person in fleet.people.";
      }
    ];

    containers.${containerName} = {
      allowedDevices = [
        {
          node = "/dev/net/tun";
          modifier = "rwm";
        }
      ];
      autoStart = true;
      # The box's user ids count as the host's in this one folder, so the box makes the sites' own folders and lets the host's
      # nginx in.
      extraFlags = [ "--bind=${runDirectory}:${runDirectory}:idmap" ];

      config =
        { lib, pkgs, ... }:
        {
          environment = {
            sessionVariables = {
              UV_PYTHON_DOWNLOADS = "never";
              UV_PYTHON_PREFERENCE = "only-system";
            };
            systemPackages = [
              pkgs.git
              pkgs.podman
              pkgs.python3
              serveFolder
              siteAdmin
              siteBox
              siteLaunch
              pkgs.uv
            ];
          };

          networking = {
            firewall.allowedTCPPorts = [ 22 ];
            nameservers = config.networking.nameservers;
            nftables = {
              enable = true;
              # All sites share this box's network. One that opens a port is reached by nobody: the firewall keeps out what comes
              # from outside, and this what comes from the other sites. Only the name resolver answers on loopback. systemd's
              # SocketBindDeny= can't do it, since a box may not load the kernel program it needs.
              tables.sites = {
                family = "inet";
                content = ''
                  chain output {
                    type filter hook output priority filter;
                    oifname "lo" ct state new meta l4proto { tcp, udp } th dport != 53 reject
                  }
                '';
              };
            };
            useDHCP = false;
            # systemd-resolved cannot take over a resolv.conf copied from the host.
            useHostResolvConf = false;
          };

          nix = {
            channel.enable = false;
            nixPath = [ "nixpkgs=${inputs.nixpkgs.outPath}" ];
            registry.nixpkgs.flake = inputs.nixpkgs;
            settings = {
              experimental-features = [
                "flakes"
                "nix-command"
              ];
              inherit (config.nix.settings) netrc-file;
              require-sigs = true;
              inherit (config.nix.settings) substituters trusted-public-keys;
            };
          };

          # `site db` looks into a site's database as the site's own user.
          security.sudo.extraRules = [
            {
              commands = [
                {
                  command = "${siteAdmin}/bin/site-admin db *";
                  options = [ "NOPASSWD" ];
                }
              ];
              users = [ "sites" ];
            }
          ];

          services = {
            openssh = {
              enable = true;
              settings = {
                AllowUsers = [ "sites" ];
                DisableForwarding = true;
                KbdInteractiveAuthentication = false;
                PasswordAuthentication = false;
                PermitRootLogin = "no";
              };
            };

            postgresql = {
              enable = true;
              authentication = lib.mkForce ''
                local all postgres peer
                local all all peer
              '';
              enableTCPIP = false;

              # Site databases have no application compatibility constraint, so they use the channel's newest major.
              # pinned: https://www.postgresql.org/support/versioning/
              package = pkgs.postgresql_19;
              settings = {
                max_connections = 32;
                shared_buffers = "128MB";
              };
            };

            resolved.enable = true;
          };

          system.stateVersion = config.system.stateVersion;

          systemd = {
            services = {
              "agent-site@" = {
                after = [
                  "network-online.target"
                  "postgresql.service"
                ];
                description = "Agent site listener and idle supervisor for %i";
                requires = [ "postgresql.service" ];
                restartIfChanged = false;
                serviceConfig = {
                  BindPaths = [ "/dev/net/tun" ];
                  DeviceAllow = [ "/dev/net/tun rwm" ];
                  ExecStart = "${siteLaunch}/bin/site-launch %i";
                  PrivateDevices = true;
                  PrivateTmp = true;
                  ProtectHome = true;
                  ProtectSystem = "strict";
                  ReadWritePaths = [
                    "/var/lib/agent-sites/kept/%i"
                    "/run/agent-sites/%i"
                  ];
                  Restart = "always";
                  RestartSec = "2s";
                  TasksMax = 512;
                  TimeoutStopSec = "20s";
                };
                wants = [ "network-online.target" ];
              };
            };

            tmpfiles.rules = [
              # Podman's state of the last boot, which it refuses to start over: /run/agent-sites is the host's, so a
              # restart of the box leaves it. Only at boot: a switch leaves running sites theirs.
              "R! /run/agent-sites/*/xdg"
              "d /var/lib/agent-sites 0711 root root -"
              "d /var/lib/agent-sites/images 0711 root root -"
              "d /var/lib/agent-sites/incoming 0700 sites sites -"
              "d /var/lib/agent-sites/kept 0711 root root -"
              "d /var/lib/agent-sites/pushed 0711 root root -"
              "d /var/lib/agent-sites/register 0700 sites sites -"
              # Root and the login both take this lock, and whoever comes first would keep it.
              "f /var/lib/agent-sites/register/sites.lock 0600 sites sites -"
            ];
          };

          users = {
            groups.sites = { };
            users.sites = {
              createHome = true;
              # `site check` shows its person what their site printed.
              extraGroups = [ "systemd-journal" ];
              group = "sites";
              home = "/var/lib/agent-sites/box";
              isNormalUser = true;
              openssh.authorizedKeys.keys = personalPushKeys ++ repositoryPushKeys;
              # sshd starts a key's forced command through this.
              shell = pkgs.bashInteractive;
            };
          };

          # A userspace driver avoids a device dependency; each image still runs as its site's own user.
          virtualisation = {
            containers.storage.rootless.settings.storage.driver = "vfs";
            podman.enable = true;
          };
        };

      forwardPorts = [
        {
          containerPort = 22;
          hostPort = fleet.agentSites.port;
          protocol = "tcp";
        }
      ];

      inherit (cfg) hostAddress localAddress;
      privateNetwork = true;
      privateUsers = "pick";

      # Agent sessions and their sites must survive the nightly host switch.
      restartIfChanged = false;
    };

    # The sites themselves are pushed again; this list says which there were.
    homelab.backup.folders = [ (dirOf registerFile) ];

    networking = {
      firewall = {
        allowedTCPPorts = [ fleet.agentSites.port ];
        allowedTCPPortRanges = [
          {
            inherit (cfg.portRange) from to;
          }
        ];
      };

      nat = {
        enable = true;
        inherit (cfg) externalInterface;
        internalInterfaces = [ "ve-${containerName}" ];
      };
    };

    # Public LAN listeners belong to the host proxy, so agent-controlled code never needs a network bind.
    # A row is a site's name, or that and an account's: too long for the default, and nginx refuses to start on one such row.
    services.nginx.mapHashBucketSize = 256;
    services.nginx.commonHttpConfig = lib.mkAfter ''
      map $http_upgrade $agent_site_lan_connection {
        default upgrade;
        "" close;
      }
      include ${lanConfigFile};
    '';

    systemd = {
      services = {
        "container@${containerName}".serviceConfig = {
          # Agent code shares idle processor time but stays behind the host's own services.
          CPUWeight = 50;
          MemoryMax = "50%";
          TasksMax = 2048;
        };

        site-sync = {
          after = [
            "container@${containerName}.service"
            "kanidm.service"
            "nginx.service"
          ];
          description = "Validate and synchronize the agent-sites register";
          path = [
            pkgs.coreutils
            pkgs.nixos-container
            pkgs.systemd
          ];
          requires = [ "container@${containerName}.service" ];
          serviceConfig = {
            ExecStart = "${siteSync}/bin/site-sync";
            # No NoNewPrivileges: it would reach `podman load` in the box, whose newuidmap has to gain them.
            PrivateTmp = true;
            ProtectHome = true;
            Type = "oneshot";
          };
          wants = [
            "kanidm.service"
            "nginx.service"
          ];
        };
      };

      timers.site-sync = {
        timerConfig = {
          OnBootSec = "30s";
          OnUnitInactiveSec = "15s";
        };
        wantedBy = [ "timers.target" ];
      };

      tmpfiles.rules = [
        # nginx reads below it; the folders in it say to whom they are open.
        "d /var/lib/agent-sites 0711 root root -"
        "d ${runDirectory} 0711 root root -"
        "f ${lanConfigFile} 0640 root ${config.services.nginx.group} -"
      ];
    };
  };
}
