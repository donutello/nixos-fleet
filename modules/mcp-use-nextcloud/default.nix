{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  # Where a box finds the app password its fleet declares.
  boxSecret = "/run/nextcloud-mcp/app-password";

  # The people who have an app password among the fleet's secrets; the others keep theirs in their home.
  secretFile =
    person: secrets + "/${config.networking.hostName}/nextcloud-app-password-${person}.age";
  boxesWithSecret = lib.filterAttrs (
    person: _: builtins.pathExists (secretFile person)
  ) config.homelab.devbox.boxes;

  # pinned: https://github.com/cbcoutinho/nextcloud-mcp-server/releases
  version = "0.272.0";

  src = pkgs.fetchFromGitHub {
    owner = "cbcoutinho";
    repo = "nextcloud-mcp-server";
    rev = "v${version}";
    hash = "sha256-O/CVba4ck8wViNXFocS3pIiW9/F0SQKwpRz8nsNdwBA=";
  };

  python = pkgs.python3.override {
    packageOverrides = final: _prev: {
      # The server requires the API client at exactly its own release, so both packages share one source pin.
      nextcloud-client = final.buildPythonPackage {
        pname = "nextcloud-client";
        inherit src version;
        pyproject = true;

        sourceRoot = "${src.name}/packages/nextcloud-client";

        build-system = [ final.uv-build ];

        dependencies = with final; [
          anyio
          caldav
          httpx2
          icalendar
          lxml
          pillow
          pydantic
          pythonvcard4
          recurring-ical-events
        ];

        pythonImportsCheck = [ "nextcloud_client" ];
      };

      # The API client reads contacts with it, and the channel doesn't package it.
      pythonvcard4 = final.buildPythonPackage {
        pname = "pythonvcard4";
        # pinned: https://pypi.org/pypi/pythonvcard4/json
        version = "0.2.0";
        pyproject = true;

        src = pkgs.fetchurl {
          hash = "sha256-I2u6J2nkWWRc+ndkB/8HhWrO1FtDcRa/QN2zm7zv220=";
          url = "https://files.pythonhosted.org/packages/34/04/02d5952a9d8cbcb9e62b4fc4f6f842e8d43aead6e307f83e6fd6f7352fbd/pythonvcard4-0.2.0.tar.gz";
        };

        build-system = [ final.setuptools ];
        dependencies = [ final.pillow ];
        pythonImportsCheck = [ "pythonvCard4" ];
      };
    };
  };

  nextcloudMcpServer = python.pkgs.buildPythonApplication {
    pname = "nextcloud-mcp-server";
    inherit src version;
    pyproject = true;

    build-system = [ python.pkgs.uv-build ];

    dependencies = with python.pkgs; [
      aiosqlite
      alembic
      anyio
      authlib
      click
      cryptography
      dynaconf
      httpx2
      jinja2
      langchain-text-splitters
      markupsafe
      mcp
      nextcloud-client
      opentelemetry-api
      opentelemetry-exporter-otlp-proto-grpc
      opentelemetry-instrumentation-asgi
      opentelemetry-instrumentation-httpx
      opentelemetry-instrumentation-logging
      opentelemetry-sdk
      packaging
      pillow
      prometheus-client
      pydantic
      pyjwt
      python-dotenv
      python-json-logger
      sqlalchemy
      starlette
      typer
      uvicorn
    ];

    # Request tracing, which nothing here collects, needs a newer instrumentation than the channel's 0.64b0. Drop the
    # patch and the relaxation once the channel has one with HTTPX2ClientInstrumentor.
    postPatch = ''
      sed -i \
        -e '/^from opentelemetry.instrumentation.httpx import ($/,/^)$/d' \
        -e '/^HTTPX2\?ClientInstrumentor().instrument()/d' \
        "$(find . -path '*/nextcloud_mcp_server/app.py' -not -path './packages/nextcloud-client/*')"
    '';
    pythonRelaxDeps = [ "opentelemetry-instrumentation-httpx" ];

    # The package itself imports nothing; its app is what every command starts.
    pythonImportsCheck = [ "nextcloud_mcp_server.app" ];

    meta = {
      description = "Nextcloud tools for MCP clients";
      homepage = "https://github.com/cbcoutinho/nextcloud-mcp-server";
      license = lib.licenses.agpl3Only;
      mainProgram = "nextcloud-mcp-server";
    };
  };

  emptySettings = pkgs.writeText "nextcloud-mcp-settings.toml" "";

  # Upstream has an application allowlist but only a tool denylist, so the course entry subtracts every other calendar tool.
  disabledCalendarTools = lib.concatStringsSep "," [
    "nc_calendar_bulk_operations"
    "nc_calendar_complete_todo"
    "nc_calendar_create_meeting"
    "nc_calendar_create_todo"
    "nc_calendar_delete_todo"
    "nc_calendar_get_event"
    "nc_calendar_list_todos"
    "nc_calendar_manage_calendar"
    "nc_calendar_search_todos"
    "nc_calendar_update_todo"
  ];

  boxModule =
    { devbox, modules, ... }:
    let
      nextcloudMcp = pkgs.writeShellApplication {
        name = "nextcloud-mcp-stdio";
        runtimeInputs = [
          pkgs.coreutils
          nextcloudMcpServer
        ];
        text = ''
          credentialFile=${boxSecret}
          [ -e "$credentialFile" ] || credentialFile="$HOME/.config/nextcloud-mcp/app-password"
          if [ ! -s "$credentialFile" ]; then
            printf 'Create a non-empty %s with a Nextcloud app password; see the mcp-use-nextcloud README.\n' "$credentialFile" >&2
            exit 1
          fi

          # Registry launchers are world-readable, so the app password is read only when its person starts the server.
          NEXTCLOUD_PASSWORD="$(cat "$credentialFile")"
          export NEXTCLOUD_PASSWORD
          export NEXTCLOUD_HOST=${lib.escapeShellArg "https://cloud.${fleet.domain}"}
          export NEXTCLOUD_USERNAME=${lib.escapeShellArg devbox.user}

          # A project directory must not redirect or reconfigure the server through dynaconf's implicit settings files.
          export NEXTCLOUD_MCP_SETTINGS_FILE=${emptySettings}

          exec nextcloud-mcp-server run --transport stdio "$@"
        '';
      };
    in
    {
      imports = [ modules.mcp-servers ];

      homelab.mcp = {
        use-nextcloud = {
          command = [
            (lib.getExe nextcloudMcp)
            "--enable-app"
            "calendar"
            "--enable-app"
            "collectives"
            "--enable-app"
            "webdav"
          ];
          enabledByDefault = false;
        };

        use-nextcloud-calendar = {
          command = [
            (lib.getExe nextcloudMcp)
            "--enable-app"
            "calendar"
          ];
          enabledByDefault = false;
          environment.MCP_DISABLED_TOOLS = disabledCalendarTools;
        };
      };
    };
in
{
  config = {
    age.secrets = lib.mapAttrs' (
      person: _:
      lib.nameValuePair "nextcloud-app-password-${person}" {
        file = secretFile person;
        # The server runs as its person, whose UID the box shares with the host account.
        mode = "0400";
        owner = person;
      }
    ) boxesWithSecret;

    containers = lib.mapAttrs' (
      person: box:
      lib.nameValuePair box.containerName {
        bindMounts.${boxSecret} = {
          hostPath = config.age.secrets."nextcloud-app-password-${person}".path;
          isReadOnly = true;
        };
      }
    ) boxesWithSecret;

    homelab.devbox.containerModules = [ boxModule ];
  };
}
