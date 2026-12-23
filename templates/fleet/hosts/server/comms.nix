{ fleet, modules, ... }:

let
  vpnClientNetwork = "10.240.0.0/24";

  # Only the certificate's public half belongs in the example; its private half remains a host secret.
  exitCertificate = builtins.toFile "vpn-exit-certificate.pem" ''
    -----BEGIN CERTIFICATE-----
    MIIBszCCAVmgAwIBAgIUTWV4YW1wbGUtZmxlZXQtdnBuLWV4aXQtY2VydDAK
    BggqhkjOPQQDAjBmMQswCQYDVQQGEwJYWDEUMBIGA1UECgwLZXhhbXBsZS1m
    bGVldDEWMBQGA1UECwwNZXhhbXBsZS1zZXJ2ZXIxKTAnBgNVBAMMIHZwbi5l
    eGFtcGxlLmNvbSBwdWJsaWMgY2VydGlmaWNhdGUwHhcNMjYwMTAxMDAwMDAw
    WhcNMzYwMTAxMDAwMDAwWjBmMQswCQYDVQQGEwJYWDEUMBIGA1UECgwLZXhh
    bXBsZS1mbGVldDEWMBQGA1UECwwNZXhhbXBsZS1zZXJ2ZXIxKTAnBgNVBAMM
    IHZwbi5leGFtcGxlLmNvbSBwdWJsaWMgY2VydGlmaWNhdGUwWTATBgcqhkjO
    PQIBBggqhkjOPQMBBwNCAARleGFtcGxlLWZsZWV0LXB1YmxpYy1jZXJ0aWZp
    Y2F0ZS1mb3ItZXZhbHVhdGlvbi1vbmx5LWRvLW5vdC1kZXBsb3kwdTA5BgNV
    HREEMjAwgg92cG4uZXhhbXBsZS5jb22CH2V4YW1wbGUtZmxlZXQtdnBuLWV4
    aXQwCgYIKoZIzj0EAwIDSQAwRgIhAGV4YW1wbGUtZmxlZXQtc2lnbmF0dXJl
    LXZhbHVlLWZvci1leGFtcGxlLXVzZS1vbmx5AiEAtDMjM5NTk3MWYzNGE0
    N2FiYzJkM2U0ZjVhNmI3YzhkOWUwZjFhMmIzYzRkNWU2ZjdhOGI5YzBk
    -----END CERTIFICATE-----
  '';
in
{
  imports = with modules; [
    after-hours-design-models
    atuin-server
    censorship-bypass-exit
    censorship-bypass-gateway
    element-call
    hermes-message-digest
    hermes-pin-updates
    kanidm
    matrix-authentication-service
    matrix-synapse
    microbin
    open-webui
    pairdrop
    rustdesk-server
    stalwart-mail
    trilium
    vaultwarden
    vikunja
    vllm-main-model
  ];

  homelab = {
    calls.publicAddress = fleet.publicAddresses.server;

    designModels = {
      apiPath = "/v1";
      designModel = "inclusionAI/Ming-Image-0.2-Design";
      layerModel = "inclusionAI/Ming-Image-0.2-Design-Layer";
      officeAddress = "10.240.0.99";
    };

    fileDrop = {
      address = "192.0.2.10";
      publicAddress = fleet.publicAddresses.server;
    };

    mainModel.places.people = [
      "alex"
      "sam"
    ];

    mail.dnsServers = [
      {
        address = "203.0.113.53";
        protocol = "udp";
      }
    ];

    passwords = {
      adminNetworks = [
        fleet.sites.home.network
        vpnClientNetwork
      ];
      mailbox = "vault-admin@${fleet.domain}";
    };

    vikunja.mailbox = "vikunja@${fleet.domain}";

    vpn = {
      cdn.yandexName = "vpn.${fleet.domain}";

      container = {
        hostAddress = "10.250.0.1";
        localAddress = "10.250.0.2";
      };

      exit = {
        address = "203.0.113.20";
        sshHostKey = fleet.sshHostKeys.server;
      };

      listenAddresses = [ "10.240.0.1/24" ];
      peerAddresses = number: [ "10.240.0.${toString (number + 10)}/32" ];
      probeUrl = "https://www.gstatic.com/generate_204";

      ruleListPins = {
        discord = {
          # pinned: https://github.com/itdoginfo/allow-domains/releases
          hash = "sha256-UWtoElFGRqjnQO03xHRAdYOpXUaYgexgCk9CGljQGgY=";
          url = "https://github.com/itdoginfo/allow-domains/releases/download/2026-12-21_18-07/discord.srs";
        };
        geoip-facebook = {
          # pinned: https://github.com/runetfreedom/russia-v2ray-rules-dat/tree/release
          hash = "sha256-VHgVz90dKBBth+bpfvxbxY7agXQMXg7iWcmwgP0OpvQ=";
          url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/020adee762d8b4674084eaebbd9868694f2da7b6/sing-box/rule-set-geoip/geoip-facebook.srs";
        };
        geoip-ru = {
          # pinned: https://github.com/runetfreedom/russia-v2ray-rules-dat/tree/release
          hash = "sha256-bnV/kLS6d7UxdZozrEannrPw367ZjlAUGTL4eV2anog=";
          url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/020adee762d8b4674084eaebbd9868694f2da7b6/sing-box/rule-set-geoip/geoip-ru.srs";
        };
        geoip-telegram = {
          # pinned: https://github.com/runetfreedom/russia-v2ray-rules-dat/tree/release
          hash = "sha256-Ektt7LzYcVF5J8FYV7JsaJj+YUyy715xHYODXpxwDCs=";
          url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/020adee762d8b4674084eaebbd9868694f2da7b6/sing-box/rule-set-geoip/geoip-telegram.srs";
        };
        geosite-ru = {
          # pinned: https://github.com/runetfreedom/russia-v2ray-rules-dat/tree/release
          hash = "sha256-RmODju4wFf7yKdrWocG58sGC/Ljl7cGU5NQbL91Bl3Y=";
          url = "https://raw.githubusercontent.com/runetfreedom/russia-v2ray-rules-dat/020adee762d8b4674084eaebbd9868694f2da7b6/sing-box/rule-set-geosite/geosite-category-ru.srs";
        };
        google-meet = {
          # pinned: https://github.com/itdoginfo/allow-domains/releases
          hash = "sha256-4Qda2S3flg1kapOzrmB1HAUuu4F2MpK7T4KL+r1wHBQ=";
          url = "https://github.com/itdoginfo/allow-domains/releases/download/2026-12-21_18-07/google_meet.srs";
        };
      };
    };
  };

  services.stalwart.stateVersion = "26.11";

  vpnExit = {
    certificate = exitCertificate;
    warp = {
      addresses = [
        "203.0.113.21"
        "2001:db8::21"
      ];
      peerPublicKey = "la0PDlEw1fXsjxMtthkOCiPEjM6C/p4hURrkBw/dohw=";
    };
  };
}
