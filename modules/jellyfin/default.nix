{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.media;
  jellyfin = config.services.jellyfin;
  inherit (cfg) libraryRoot;
  port = 8096;
  backupDirectory = "/var/backup/jellyfin";
  backupDatabase = "${backupDirectory}/jellyfin.db";
  liveDatabase = "${jellyfin.dataDir}/data/jellyfin.db";
  oidcPluginDirectory = "${jellyfin.dataDir}/plugins/SSO-OIDC-Authentication_2.2.0.0";
  oidcConfiguration = "${jellyfin.dataDir}/plugins/configurations/Jellyfin.Plugin.OIDC.xml";
  oidcIdentityMap = "${jellyfin.dataDir}/plugins/configurations/Jellyfin.Plugin.OIDC.UserProviderMap.json";
  openSubtitlesPluginDirectory = "${jellyfin.dataDir}/plugins/opensubtitles";
  openSubtitlesConfiguration = "${jellyfin.dataDir}/plugins/configurations/Jellyfin.Plugin.OpenSubtitles.xml";
  sharedDirectory = {
    group = "media";
    mode = "2775";
    user = "root";
  };

  oidcPlugin = pkgs.fetchzip {
    hash = "sha256-MFun4GazWYcUhDkCKtTC4Q3zfViRR0/rHh59DExTqTU=";
    stripRoot = false;
    # pinned: https://github.com/aussierk/jellyfin-plugin-oidc/releases
    url = "https://github.com/aussierk/jellyfin-plugin-oidc/releases/download/v2.2.0.0-rc.26/oidc-rbac.zip";
  };

  openSubtitlesPlugin = pkgs.fetchzip {
    hash = "sha256-If7p65jk2tbRJsKBSKJFrnW8/++MaDcRK0azfc8gco0=";
    stripRoot = false;
    # pinned: https://github.com/jellyfin/jellyfin-plugin-opensubtitles/releases
    url = "https://github.com/jellyfin/jellyfin-plugin-opensubtitles/releases/download/v25/open-subtitles_25.0.0.0.zip";
  };

  networkConfig = pkgs.writeText "jellyfin-network.xml" ''
    <?xml version="1.0" encoding="utf-8" standalone="yes"?>
    <NetworkConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
      <InternalHttpPort>${toString port}</InternalHttpPort>
      <LocalNetworkAddresses>
        <string>127.0.0.1</string>
      </LocalNetworkAddresses>
      <KnownProxies>
        <string>127.0.0.1</string>
      </KnownProxies>
      <AutoDiscovery>false</AutoDiscovery>
      <EnableRemoteAccess>true</EnableRemoteAccess>
    </NetworkConfiguration>
  '';

  systemConfig = pkgs.writeText "jellyfin-system.xml" ''
    <?xml version="1.0" encoding="utf-8" standalone="yes"?>
    <ServerConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
      <IsStartupWizardCompleted>false</IsStartupWizardCompleted>
      <QuickConnectAvailable>true</QuickConnectAvailable>
      <PluginRepositories />
    </ServerConfiguration>
  '';

  # The plugin writes its sign-in button only when somebody saves its settings page, so a new server is given it here,
  # between the plugin's own markers, which lets a later save replace it.
  brandingConfig = pkgs.writeText "jellyfin-branding.xml" ''
    <?xml version="1.0" encoding="utf-8"?>
    <BrandingOptions xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
      <LoginDisclaimer>&lt;!-- oidc-sso-buttons:start --&gt;
    &lt;div id="oidc-sso-buttons" class="readOnlyContent"&gt;
      &lt;a class="raised button-submit block emby-button oidc-sso-btn" target="_self" href="/sso/OIDC/Start/kanidm"&gt;&lt;span&gt;Kanidm&lt;/span&gt;&lt;/a&gt;
      &lt;a class="fieldDescription" target="_self" href="/sso/OIDC/QuickConnect/kanidm"&gt;Sign in a device with Kanidm (Quick Connect)&lt;/a&gt;
    &lt;/div&gt;
    &lt;!-- oidc-sso-buttons:end --&gt;</LoginDisclaimer>
      <CustomCss>/* oidc-sso-buttons:start */
    #loginPage .manualLoginForm, #loginPage .readOnlyContent .btnForgotPassword { display: none }
    /* oidc-sso-buttons:end */</CustomCss>
      <SplashscreenEnabled>false</SplashscreenEnabled>
    </BrandingOptions>
  '';

  pluginUpdateTaskConfig = pkgs.writeText "jellyfin-plugin-update-triggers.js" "[]\n";

  processorEncodingConfig = pkgs.writeText "jellyfin-encoding.xml" ''
    <?xml version="1.0" encoding="utf-8"?>
    <EncodingOptions xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
      <HardwareAccelerationType>none</HardwareAccelerationType>
      <EnableHardwareEncoding>false</EnableHardwareEncoding>
      <AllowHevcEncoding>false</AllowHevcEncoding>
      <AllowAv1Encoding>false</AllowAv1Encoding>
    </EncodingOptions>
  '';

  oidcConfig = pkgs.writeText "jellyfin-oidc.xml" ''
    <?xml version="1.0" encoding="utf-8"?>
    <PluginConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
      <Providers>
        <OidcProviderConfig>
          <ProviderId>kanidm</ProviderId>
          <DisplayName>Kanidm</DisplayName>
          <Authority>https://login.${fleet.domain}/oauth2/openid/jellyfin</Authority>
          <ClientId>jellyfin</ClientId>
          <ClientSecretFile>${config.age.secrets.kanidm-jellyfin.path}</ClientSecretFile>
          <Scopes>openid profile email groups_name</Scopes>
          <RoleClaim>groups</RoleClaim>
          <UsernameClaim>preferred_username</UsernameClaim>
          <DisplayNameClaim>name</DisplayNameClaim>
          <EmailClaim>email</EmailClaim>
          <EmailVerifiedClaim>email_verified</EmailVerifiedClaim>
          <Enabled>true</Enabled>
          <StrictAccessTokenValidation>true</StrictAccessTokenValidation>
        </OidcProviderConfig>
      </Providers>
      <RoleMappings>
        <RoleMapping>
          <RoleName>jellyfin-admins</RoleName>
          <ProviderFilter>kanidm</ProviderFilter>
          <IsAdmin>true</IsAdmin>
          <EnableAllLibraries>true</EnableAllLibraries>
        </RoleMapping>
        <RoleMapping>
          <RoleName>jellyfin-users</RoleName>
          <ProviderFilter>kanidm</ProviderFilter>
          <EnableAllLibraries>true</EnableAllLibraries>
          <EnableMediaPlayback>true</EnableMediaPlayback>
          <EnableRemoteAccess>true</EnableRemoteAccess>
          <EnableTranscodeAudio>true</EnableTranscodeAudio>
          <EnableTranscodeVideo>true</EnableTranscodeVideo>
        </RoleMapping>
      </RoleMappings>
      <AutoCreateUsers>true</AutoCreateUsers>
      <MigrateLocalUsers>true</MigrateLocalUsers>
      <AllowedGroups>
        <string>jellyfin-users</string>
      </AllowedGroups>
      <ManageUserPolicy>true</ManageUserPolicy>
      <EnableLibraryAccessManagement>true</EnableLibraryAccessManagement>
      <ManageLoginButtonBranding>true</ManageLoginButtonBranding>
      <HideManualLogin>true</HideManualLogin>
      <LoginTitle>Please sign in</LoginTitle>
      <LoginSubtitle>Use Kanidm, or Quick Connect on a TV or phone.</LoginSubtitle>
      <ServerBaseUrl>https://media.${fleet.domain}</ServerBaseUrl>
    </PluginConfiguration>
  '';
in
{
  imports = [
    ../nginx-edge
    ../restic-backup
  ];

  options.homelab.media = {
    cardDevice = lib.mkOption {
      default = null;
      description = ''
        The graphics render node used for Quick Sync when transcodeOnCard is true. The importing host sets this from
        its own graphics hardware.
      '';
      type = lib.types.nullOr lib.types.path;
    };
    libraryRoot = lib.mkOption {
      description = ''
        Absolute directory on bulk storage containing the films and series libraries. The importing host sets this;
        the download service writes finished downloads into the same two subdirectories.
      '';
      type = lib.types.path;
    };
    openSubtitlesSecret = lib.mkOption {
      description = ''
        Base name, without the .age suffix, of this host's OpenSubtitles plugin-configuration secret. The module
        resolves it as secrets/<host>/<name>.age. The decrypted file is the plugin's complete PluginConfiguration
        XML document, including its username and password.
      '';
      type = lib.types.strMatching "[a-z0-9]+(-[a-z0-9]+)*";
    };
    transcodeOnCard = lib.mkOption {
      default = false;
      description = ''
        Whether transcoding uses the shared graphics card through Quick Sync. The host sets this from the card's out
        switch; false uses processor-based H.264 encoding with AV1 encoding disabled.
      '';
      type = lib.types.bool;
    };
  };

  config = {
    age.secrets = {
      kanidm-jellyfin = {
        file = secrets + "/shared/kanidm-jellyfin.age";
        # The sign-in module's declaration takes precedence when both services share a host.
        group = lib.mkDefault jellyfin.group;
        mode = "0400";
        owner = lib.mkDefault jellyfin.user;
      };
      open-subtitles = {
        file = secrets + "/${config.networking.hostName}/${cfg.openSubtitlesSecret}.age";
        inherit (jellyfin) group;
        mode = "0400";
        owner = jellyfin.user;
      };
    };

    assertions = [
      {
        assertion = cfg.transcodeOnCard -> cfg.cardDevice != null;
        message = "homelab.media.cardDevice must name the render node when card transcoding is enabled.";
      }
    ];

    environment.systemPackages = [ pkgs.sqlite ];

    hardware.graphics = lib.mkIf cfg.transcodeOnCard {
      enable = true;
      extraPackages = [
        pkgs.intel-media-driver
        pkgs.vpl-gpu-rt
      ];
    };

    homelab = {
      backup = {
        folders = [
          backupDatabase
          "${jellyfin.configDir}/ScheduledTasks"
          "${jellyfin.configDir}/network.xml"
          "${jellyfin.configDir}/system.xml"
          oidcIdentityMap
          oidcConfiguration
          "${jellyfin.dataDir}/root/default"
        ];
        postBackup = ''
          rm -rf ${lib.escapeShellArg backupDirectory}
        '';
        # SQLite's online backup produces a consistent snapshot without stopping playback or copying a live WAL.
        preBackup = ''
          rm -rf ${lib.escapeShellArg backupDirectory}
          install -d -m 0700 ${lib.escapeShellArg backupDirectory}
          ${pkgs.sqlite}/bin/sqlite3 ${lib.escapeShellArg liveDatabase} ".backup '${backupDatabase}'"
          chmod 0600 ${lib.escapeShellArg backupDatabase}
        '';
      };

      proxy.media = {
        clientMaxBodySize = "64m";
        logRequestTarget = true;
        inherit port;
      };
    };

    services.jellyfin = {
      enable = true;
      forceEncodingConfig = cfg.transcodeOnCard;
      hardwareAcceleration = lib.mkIf cfg.transcodeOnCard {
        enable = true;
        device = cfg.cardDevice;
        type = "qsv";
      };
      openFirewall = false;
      transcoding = {
        enableHardwareEncoding = cfg.transcodeOnCard;
        hardwareEncodingCodecs = {
          av1 = cfg.transcodeOnCard;
          hevc = false;
        };
      };
    };

    # Until its first administrator exists, Jellyfin lets any visitor become it. The other two prefixes are its old names for the root.
    services.nginx.virtualHosts."media.${fleet.domain}".locations."~* ^/((emby|mediabrowser)/)*startup(/|$)".return =
      "403";

    systemd = {
      services.jellyfin = {
        environment = lib.mkIf cfg.transcodeOnCard {
          LIBVA_DRIVER_NAME = "iHD";
        };
        preStart = lib.mkBefore ''
          install -d -m 0700 ${lib.escapeShellArg jellyfin.configDir}

          # Seeding only an absent network file preserves the first-start wizard and later administrative changes.
          if [ ! -e ${lib.escapeShellArg "${jellyfin.configDir}/network.xml"} ]; then
            install -m 0640 ${networkConfig} ${lib.escapeShellArg "${jellyfin.configDir}/network.xml"}
          fi

          if [ ! -e ${lib.escapeShellArg "${jellyfin.configDir}/system.xml"} ]; then
            install -m 0640 ${systemConfig} ${lib.escapeShellArg "${jellyfin.configDir}/system.xml"}
          fi

          if [ ! -e ${lib.escapeShellArg "${jellyfin.configDir}/branding.xml"} ]; then
            install -m 0640 ${brandingConfig} ${lib.escapeShellArg "${jellyfin.configDir}/branding.xml"}
          fi

          # The package lock is the only updater. Empty repositories and triggers stop catalogue fetches and automatic plugin installs without disabling metadata providers.
          ${pkgs.xmlstarlet}/bin/xmlstarlet ed -L \
            --delete '/ServerConfiguration/PluginRepositories/*' \
            --delete '/ServerConfiguration/QuickConnectAvailable' \
            --subnode '/ServerConfiguration' -t elem -n QuickConnectAvailable -v true \
            ${lib.escapeShellArg "${jellyfin.configDir}/system.xml"}
          chmod 0640 ${lib.escapeShellArg "${jellyfin.configDir}/system.xml"}

          install -d -m 0700 ${lib.escapeShellArg "${jellyfin.configDir}/ScheduledTasks"}
          install -m 0640 ${pluginUpdateTaskConfig} ${lib.escapeShellArg "${jellyfin.configDir}/ScheduledTasks/f9b057c0-54e9-e6da-ee4a-88ffd146a403.js"}

          ${lib.optionalString (!cfg.transcodeOnCard) ''
            # Removing the card must also remove its encoding permissions from an existing state directory.
            install -m 0640 ${processorEncodingConfig} ${lib.escapeShellArg "${jellyfin.configDir}/encoding.xml"}
          ''}

          install -d -m 0750 \
            ${lib.escapeShellArg "${jellyfin.dataDir}/plugins"} \
            ${lib.escapeShellArg "${jellyfin.dataDir}/plugins/configurations"}

          # Upstream upgrades require a fresh directory because old bundled assemblies must not survive beside new ones.
          rm -rf ${lib.escapeShellArg oidcPluginDirectory}
          install -d -m 0750 ${lib.escapeShellArg oidcPluginDirectory}
          for plugin_file in ${oidcPlugin}/*; do
            install -m 0640 \
              "$plugin_file" "${oidcPluginDirectory}/$(basename "$plugin_file")"
          done

          # The plugin writes discovery pins into its configuration; replacing that file on every start would return each login to trust-on-first-use.
          if [ ! -e ${lib.escapeShellArg oidcConfiguration} ]; then
            install -m 0600 ${oidcConfig} ${lib.escapeShellArg oidcConfiguration}
          fi

          rm -rf ${lib.escapeShellArg openSubtitlesPluginDirectory}
          install -d -m 0750 ${lib.escapeShellArg openSubtitlesPluginDirectory}
          install -m 0640 \
            ${lib.escapeShellArg "${openSubtitlesPlugin}/Jellyfin.Plugin.OpenSubtitles.dll"} \
            ${lib.escapeShellArg "${openSubtitlesPluginDirectory}/Jellyfin.Plugin.OpenSubtitles.dll"}
          install -m 0640 \
            ${lib.escapeShellArg "${openSubtitlesPlugin}/meta.json"} \
            ${lib.escapeShellArg "${openSubtitlesPluginDirectory}/meta.json"}

          # Jellyfin rewrites this file when credentials fail or an administrator saves it, so the secret is copied rather than linked.
          install -m 0600 \
            ${lib.escapeShellArg config.age.secrets.open-subtitles.path} \
            ${lib.escapeShellArg openSubtitlesConfiguration}
        '';
        serviceConfig.ReadOnlyPaths = [ libraryRoot ];
        unitConfig.RequiresMountsFor = [ libraryRoot ];
      };

      # The download writer shares group-write access; Jellyfin's unit receives the same tree read-only.
      tmpfiles.settings.media = {
        "${libraryRoot}".d = sharedDirectory;
        "${libraryRoot}/films".d = sharedDirectory;
        "${libraryRoot}/series".d = sharedDirectory;
      };
    };

    users = {
      groups.media = { };
      users.jellyfin.extraGroups = [ "media" ] ++ lib.optional cfg.transcodeOnCard "render";
    };
  };
}
