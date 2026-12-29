let
  domain = "example.com";
  agentSitesDomain = "example.net";
  cacheName = "cache.${domain}";
  alexEmail = "alex@${domain}";
  printerAddress = "10.0.1.16";
in
{
  # Only admins open shared secrets and administer the servers.
  admins = [ "alex" ];

  agentSites = {
    domain = agentSitesDomain;
    host = "server";
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA8wKxcd1UYl/Yp2rVZDrt6eq4tG6DHbcc8XaxRJr+k1";
    port = 26;
  };

  alerts = {
    homeserver = "https://matrix.${domain}";
    room = "#alerts:example.com";
  };

  cache = {
    name = cacheName;
    publicKey = "${cacheName}-1:la0PDlEw1fXsjxMtthkOCiPEjM6C/p4hURrkBw/dohw=";
    url = "https://${cacheName}";
  };

  certificateContact = alexEmail;

  configRepository = {
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA8wKxcd1UYl/Yp2rVZDrt6eq4tG6DHbcc8XaxRJr+k1";
    url = "ssh://forgejo@git.${domain}/alex/nixos-config.git";
  };

  inherit domain;

  hostAdmins = {
    server = [ "alex" ];
    desktop = [ "sam" ];
    gpu-desktop = [ "alex" ];
  };

  # A machine needs an identity here only to decrypt its own secrets.
  hostIdentities = {
    server = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILsTIjhf/OcSZ5YV5egKSM3jbMiEBRQ5KPcnaA5bNT5Q";
    desktop = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINU8pRM0o7f26IriPjkHJqRGmNBSlsOmAEo4iqehrcjQ";
  };

  inference = {
    helpers = {
      baseUrl = "https://ai-server.${domain}/v1";
      embedding = "gemma-embedding2";
      image = "qwen-image-2.1";
      speechToText = {
        multilingual = "whisper-large-v3";
        russian = "gigaam-v3";
      };
    };
    main = {
      baseUrl = "https://ai-server.${domain}/v1";
      contextTokens = 262144;
      model = "main-model";
    };
  };

  # Each listed person gets a separate notebook server because the application is single-user.
  notebooks = {
    host = "server";
    people = [ "alex" ];
  };

  people = {
    alex = {
      boxSshPort = 28;
      claudeCodeOutputStyle = "Explanatory";
      email = alexEmail;
      fleetKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMsyHpUQwkejvCeUBdwHp9TEYHNjNeViVKerOSI6Pi+7";
      matrix = "@alex:${domain}";
    };
    sam = {
      boxSshPort = 29;
      email = "sam@${domain}";
      fleetKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMXZH8tPygKrtJ4vIMJUcgf363dHHE7VeugQhvR09Ju6";
      matrix = "@sam:${domain}";
    };
  };

  printers = {
    printer = {
      address = printerAddress;
      model = "Brother DCP-L2560DW";
      users = [
        "alex"
        "sam"
      ];
    };
  };

  publicAddresses = {
    server = "203.0.113.10";
  };

  # Each Home Assistant instance is its own sign-in client because each home has its own people.
  signIn = {
    homeAssistantHosts = [ "server" ];
    host = "server";
    # Keep this identifier stable: it is part of Matrix's sign-in callback address.
    matrixProviderId = "01MA901PJE30W43C0YRH3Q3J4W";
  };

  sites = {
    home = {
      addresses = {
        gateway = {
          address = "10.0.0.1";
        };
        server = {
          address = "10.0.0.16";
          mac = "00:00:5e:00:53:01";
        };
        desktop = {
          address = "10.0.0.32";
          mac = "00:00:5e:00:53:02";
        };
        printer = {
          address = printerAddress;
          mac = "00:00:5e:00:53:03";
        };
      };
      network = "10.0.0.0/16";
      router = "gateway";
    };
  };

  sshHostKeys = {
    server = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN6UtippJsm/zFeVC/Zc0nHyKZeK5X8VPYDIZEzRrlEh";
    desktop = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICSXASrY/4INFfApH7jCPSXueFmS7nTaNiehTZvYtJzv";
  };

  vpn = {
    upstreamPublicKeySha256 = "r3P+c9pOGh+WIJNWJOaFUeWtqLOnXWqrFR1yHrIq3Bs=";
    upstreamCertificatePinSha256 = "4c5232e7dcec945dbfc44ac68fc1cd9f0ea06d5fad8958414e8360025c21e5b7";
    usagePublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ+zJfEqnSHIaQmTnrIgh7gy7v7/czqoYeT67oXmSchw";
  };
}
