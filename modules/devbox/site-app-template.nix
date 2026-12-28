let
  # Bundled SVG rendering and template-registered custom series keep visual descriptions data-only.
  # pinned: https://github.com/apache/echarts/releases
  echartsVersion = "6.1.0";
  # pinned: https://registry.npmjs.org/@sveltejs/vite-plugin-svelte/latest
  vitePluginSvelteVersion = "7.3.3";
  # pinned: https://registry.npmjs.org/openapi-typescript/latest
  openApiTypescriptVersion = "7.13.0";
  # pinned: https://registry.npmjs.org/svelte/latest
  svelteVersion = "5.61.1";
  # pinned: https://registry.npmjs.org/svelte-check/latest
  svelteCheckVersion = "4.8.1";
  # openapi-typescript accepts TypeScript 5.x, so the newer TypeScript major cannot be selected for the whole application.
  # pinned: https://github.com/microsoft/TypeScript/releases
  typescriptVersion = "5.9.3";
  # pinned: https://registry.npmjs.org/vite/latest
  viteVersion = "8.4.4";
  # pinned: https://pypi.org/pypi/fastapi/json
  fastapiConstraint = ">=0.168";
  # pinned: https://pypi.org/pypi/psycopg/json
  psycopgConstraint = "~=3.3";
  # pinned: https://pypi.org/pypi/uvicorn/json
  uvicornConstraint = ">=0.57";
  # pinned: https://hub.docker.com/_/python
  pythonImage = "docker.io/library/python:3.14-slim";
  # The devbox builds with the version the server runs, or compiled libraries in vendor/ don't load there.
  pythonVersion = builtins.head (builtins.match ".*:([0-9.]+)-slim" pythonImage);
  # pinned: https://hub.docker.com/_/node
  nodeImage = "docker.io/library/node:24-slim";
  # pinned: https://github.com/astral-sh/uv/releases
  uvImage = "ghcr.io/astral-sh/uv:0.13.10";

  # The copies are committed, so the repository also builds where no workspace surrounds it.
  copyStyle = folder: ''
    skill=../.agents/skills/publish-site
    if [ -d "$skill/fonts" ]; then
      mkdir -p ${folder}/fonts
      # The skill's own files are read-only, and a copy that kept that could not be replaced by the next one.
      install -m 0644 "$skill/site.css" ${folder}/site.css
      install -m 0644 "$skill/fonts/"* ${folder}/fonts/
    elif [ ! -f ${folder}/site.css ]; then
      printf 'run project refresh in the enclosing workspace first\n' >&2
      exit 1
    fi
  '';

  projectBase = (import ./templates.nix).project;

  designRules = ''
    ## Screens

    Follow `../.agents/skills/publish-site/DESIGN.md`; its rules apply here in full:

    - Copy the real `site.css` and `fonts/`; build local rules only from their tokens. Nothing loads from a CDN at run
      time.
    - Use `.bar`, `.shell`, `.index`, `<main>`, `.flow` and `.row` as the gallery demonstrates. Use the screen's width;
      only running paragraphs keep a reading measure. Tables take the width their columns need, without nested scrolling
      boxes.
    - A card is only for a separate object. Sections of one page stay on the background. Use the shared controls, tags,
      callouts, steps, threads, diff and empty-state pieces rather than inventing parallels.
    - Every visible control must have an effect its person understands. Put additions and changes where that person
      already looks. Keep one primary action per view and state in words as well as colour.
    - Keep the single cobalt accent, the supplied type and spacing scales, and light and dark themes. No gradients,
      second accent, emoji icons, one-theme colours or arbitrary sizes.
    - A question and its answer stay together in `.qa`, each under its own tag.
    - Check 375 px and 1920 px, light and dark, and look at the screenshots before calling visual work done.
  '';

  visualDocumentation = ''
    ## Visuals

    Use `src/lib/Visual.svelte` for every chart, metric, table and diagram. Its `description` property is JSON data,
    never an ECharts options object, JavaScript, an expression, HTML or a URL to executable content. The component
    supplies all renderers and callbacks, reads the current theme's `--viz-*` tokens, gives the visual its caption and
    values on hover, tap or keyboard focus, and adds a **Show the data** table. Thus agent-written code never runs in
    the page. ECharts is bundled by Vite; no renderer, worker, WASM, font or map is fetched at run time.

    Every description has `kind` and `caption`; the caption states the point, not merely the subject. The shapes are:

    | `kind` | Data after `kind` and `caption` |
    |---|---|
    | `stat` | `label`, `value`, optional `note`, optional `spark: number[]`. |
    | `stats` | `tiles`: an array of the `stat` fields, for one row of stat tiles. |
    | `hero` | `label`, `value`, optional `note`, for the page's one principal figure. |
    | `meter` | `label`, numeric `value` and `max`, optional `note`. |
    | `meters` | `items`: an array of `{ label, value, max, note? }`. |
    | `segmented` | `segments`: `{ label, value }[]`, for the tall, thin segmented bar. More than eight segments fold into `Other`. |
    | `table` | `columns: string[]` and `rows: (string \| number \| null)[][]`. |
    | `column`, `bar`, `grouped`, `stacked`, `line`, `area`, `multi-line` | `labels: (string \| number)[]` and `series: { name, values: (number \| null)[] }[]`; optional `xName`, `yName`. `bar` is horizontal; grouped and stacked describe their bar arrangement. |
    | `ranked` | The common chart shape with exactly one series; it is sorted into ranked horizontal bars. |
    | `histogram` | The common chart shape with one series. `labels` are the already computed bins and `values` their counts; binning is deliberately not done in the browser. |
    | `heatmap` | `x` and `y` label arrays and `values: [xIndex, yIndex, value][]`. Empty cells use `null`. One sequential hue runs light to dark. |
    | `emphasis` | The common chart shape with `emphasis: <series index>`; that series takes `--viz-1`, the others `--viz-other`. |
    | `diverging-bar`, `diverging-stacked` | The common chart shape and optional numeric `baseline` (zero by default). Negative and positive values use the two diverging hues around the neutral middle. The stacked form is horizontal. |
    | `diverging-line` | The common chart shape and optional `baseline`; the zero or stated baseline is drawn explicitly. |
    | `dumbbell` | `labels`, `start`, `end`, with optional `startName` and `endName`. Values are precomputed; the registered custom renderer draws the line and both marks. |
    | `scatter`, `bubble` | `points: { x, y, name?, series?, size? }[]`; `size` is required for bubble. At most three groups are used, with later groups folded into `Other`. |
    | `small-multiples` | `panels: { name, chart: "column" \| "line" \| "area", labels, series }[]`. Each panel has its own single y-axis and repeats the same form. |
    | `number-line` | `points: { x, label, group? }[]`, optional `min` and `max`. |
    | `function` | `x: { min, max, label? }`, `parameters: { name, value, min, max, step }[]`, and `terms: { parameter, power }[]`. This is a polynomial plot: each slider changes a coefficient, without evaluating a supplied expression. |
    | `run` | `chart: "column" \| "line" \| "area"` and `frames: { label, labels, series }[]`. The step slider plays an algorithm one data frame at a time. |
    | `diagram` | `view: "data-flow" \| "components" \| "before-after" \| "states"`, `nodes: { id, label, x, y, group? }[]`, and `edges: { from, to, label }[]`. Coordinates are drawing units. Every edge must have a label; arrows and labels come from the data. |

    Pick the form from the data's job before colour. Series consume `--viz-1` through `--viz-8` in order and never cycle;
    after eight, fold the remainder into `Other`. Heatmaps use `--viz-seq-1…7`; diverging displays use `--viz-neg`,
    `--viz-mid` and `--viz-pos`. Never add a second y-axis. Two or more series get a legend, and up to four line series
    get direct labels. Text stays in text colours. At rest a chart shows its marks, axes and series identification;
    values and call-outs appear on interaction. Include enough visible labels or the supplied table where a palette slot
    has low contrast.
  '';

  makeTemplate =
    { flakePackages, repositoryFiles }:
    projectBase
    // {
      files = projectBase.files // {
        "nix/flake.nix" = ''
          {
            inputs.nixpkgs.url = "nixpkgs";

            outputs =
              { nixpkgs, ... }:
              let
                system = "x86_64-linux";
                pkgs = nixpkgs.legacyPackages.''${system};
              in
              {
                devShells.''${system}.default = pkgs.mkShell {
                  packages = with pkgs; ${flakePackages};
                };
              };
          }
        '';
      };
      repository = projectBase.repository // {
        files = projectBase.repository.files // repositoryFiles;
      };
    };
in
{
  full = makeTemplate {
    flakePackages = "[ nodejs postgresql_19 python3 uv ]";
    repositoryFiles = {
      ".gitignore" = ''
        .envrc
        .venv/
        *.pyc
        __pycache__/
        dist/
        node_modules/
        openapi.json
        src/api/schema.ts
        vendor/
      '';

      ".python-version" = ''
        ${pythonVersion}
      '';

      "AGENTS.md" = ''
        # Project

        Repository instructions, documentation and skills live here. Box and workflow configuration stays in the enclosing
        workspace.

        ## Application

        FastAPI owns the public HTTP API and serves the frontend built into `dist/`. Declare request bodies as Pydantic models
        and every JSON response with `response_model`. Keep startup and shutdown in the lifespan handler; do not add deprecated
        FastAPI event hooks.

        `app.openapi` must remain importable without PostgreSQL or a built frontend. Generate `openapi.json` and
        `src/api/schema.ts` with `bash scripts/check`; both are generated files. Frontend API code imports the generated types
        rather than declaring a second copy of a request or response shape.

        Use psycopg 3's asynchronous API and plain, parameterised SQL. Do not add an ORM. Connections take their site, socket
        and credentials from the libpq environment. Keep connections receiving notifications in autocommit mode. Live updates
        use server-sent events; do not add a second realtime transport.

        The sites login supplies `X-Site-Account-Number` and `X-Site-Account-Name`. They are absent for an anonymous viewer
        of a public site and during local development. The application does not authenticate those headers itself or create
        another account system.

        The public application and `app/agent.py` are separate ASGI applications. `scripts/serve` binds them only to
        `$SITE_SOCKET` and `$SITE_AGENT_SOCKET` respectively. Every agent-only route belongs in the latter; never mount it on
        the public application. Arrival on the agent socket is the sole proof of an agent request: a local caller, a header or
        a request through the public socket proves nothing. Hosted code opens no TCP or UDP listener. `scripts/develop` is the
        deliberate local exception and serves only the public application on a loopback port.

        Keep durable uploaded files under `SITE_DATA_DIR`, never in the pushed application tree. Local development uses a
        disposable PostgreSQL cluster under `/tmp`; no development database or dependency directory belongs in a push.

        ${designRules}

        ${visualDocumentation}

        ## Svelte 5

        Write rune-based Svelte 5 with TypeScript:

        - Destructure props from `$props()`, including their TypeScript types and defaults.
        - Use `$state(...)` for mutable state. Use `$state.raw(...)` only for values replaced as a whole rather than mutated.
        - Use `$derived(...)` for derived expressions and `$derived.by(() => ...)` for derived values needing statements.
        - Use `$effect(...)` for side effects that belong to component state, with cleanup returned from the effect.
        - Attach DOM handlers as properties such as `onclick={handler}` and `onsubmit={submit}`.
        - Pass rendered content through the `children` prop and snippets. Notify parents through callback props.

        Do not use `export let`, top-level `$:` statements, `on:event` directives, `<slot>` or `slot` attributes, or
        `createEventDispatcher`; those are the older component forms.

        ## Learnings
      '';

      "README.md" = ''
        # Site application

        A FastAPI, Svelte 5 and PostgreSQL site. The backend and frontend share one OpenAPI description, and the frontend is
        built by Vite into files served by FastAPI. Declarative charts and diagrams are rendered by the bundled visual
        component, with no runtime CDN dependency.

        From the repository directory:

        ```sh
        bash scripts/bootstrap
        bash scripts/check
        bash scripts/develop
        ```

        `bootstrap` creates `.venv`, installs the Python and Node dependencies, copies the shared style and runs the checks.
        Run it again after changing dependency constraints, and commit both lock files and the copied style: a push to `main`
        builds the `Dockerfile` from the repository alone. `check` regenerates the
        OpenAPI and TypeScript types, type-checks the frontend, compiles the Python sources and builds `dist/`.

        `develop` creates a throwaway PostgreSQL cluster under `/tmp`, starts it on a local Unix socket, builds the application
        and serves the public application on an available loopback TCP port. Stopping the command stops PostgreSQL and removes
        the cluster. Python libraries stay in `.venv`; Node and PostgreSQL come from the workspace flake.

        ## Publish

        ```sh
        bash scripts/push
        ```

        The push script runs the checks, installs the Python dependencies as regular files in a staging tree, adds the built
        frontend and calls `site push`. The repository directory's name remains the site's name. On the sites box,
        `scripts/serve` starts the public ASGI application on `$SITE_SOCKET` and the agent-only ASGI application on
        `$SITE_AGENT_SOCKET`. Neither application opens a network listener. Local development's TCP listener is not used in a
        hosted deployment.

        Libpq environment variables connect the application to its own database over the local socket. The database survives
        pushes and disappears with the site. A push replaces only application files. Store files that must survive a push under
        `SITE_DATA_DIR`.

        The viewer endpoint returns the immutable account number and preferred name supplied by the sites login, or null values
        for an anonymous public viewer. Access control remains at the proxy. The separate agent application exposes its routes
        only on the agent socket.
      '';

      "app/__init__.py" = "";

      "app/agent.py" = ''
        from fastapi import FastAPI

        from .main import Note, lifespan, list_notes

        app = FastAPI(lifespan=lifespan)


        @app.get("/api/agent/notes", response_model=list[Note])
        async def agent_notes() -> list[Note]:
            return await list_notes()
      '';

      "app/database.py" = ''
        from collections.abc import AsyncIterator
        from contextlib import asynccontextmanager

        import psycopg
        from psycopg import AsyncConnection
        from psycopg.rows import dict_row


        @asynccontextmanager
        async def database() -> AsyncIterator[AsyncConnection]:
            # Empty conninfo lets libpq select the site's socket, user and database.
            connection = await psycopg.AsyncConnection.connect(
                autocommit=True,
                row_factory=dict_row,
            )
            async with connection:
                yield connection
      '';

      "app/main.py" = ''
        import json
        from collections.abc import AsyncIterator
        from contextlib import asynccontextmanager
        from datetime import datetime
        from pathlib import Path

        from fastapi import FastAPI, Request
        from fastapi.responses import FileResponse, StreamingResponse
        from fastapi.staticfiles import StaticFiles
        from pydantic import BaseModel, Field

        from .database import database

        DIST = Path(__file__).resolve().parent.parent / "dist"
        EVENT_CHANNEL = "site_app_events"
        ACCOUNT_HEADER = "X-Site-Account-Number"
        NAME_HEADER = "X-Site-Account-Name"


        class NoteInput(BaseModel):
            text: str = Field(min_length=1, max_length=1000)


        class Note(BaseModel):
            id: int
            text: str
            created_at: datetime


        class Viewer(BaseModel):
            account: str | None
            name: str | None


        @asynccontextmanager
        async def lifespan(_: FastAPI) -> AsyncIterator[None]:
            async with database() as connection, connection.transaction():
                # The page and the agent's service start together, and IF NOT EXISTS fails for the second of two at once.
                await connection.execute("SELECT pg_advisory_xact_lock(1)")
                await connection.execute(
                    """
                    CREATE TABLE IF NOT EXISTS notes (
                        id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
                        text text NOT NULL CHECK (char_length(text) BETWEEN 1 AND 1000),
                        created_at timestamptz NOT NULL DEFAULT now()
                    )
                    """
                )
            yield


        app = FastAPI(lifespan=lifespan)


        @app.get("/api/viewer", response_model=Viewer)
        async def get_viewer(request: Request) -> Viewer:
            return Viewer(
                account=request.headers.get(ACCOUNT_HEADER),
                name=request.headers.get(NAME_HEADER),
            )


        @app.get("/api/notes", response_model=list[Note])
        async def list_notes() -> list[Note]:
            async with database() as connection:
                async with connection.cursor() as cursor:
                    await cursor.execute(
                        "SELECT id, text, created_at FROM notes ORDER BY id"
                    )
                    rows = await cursor.fetchall()
            return [Note(**row) for row in rows]


        @app.post("/api/notes", response_model=Note, status_code=201)
        async def create_note(note: NoteInput) -> Note:
            async with database() as connection:
                async with connection.cursor() as cursor:
                    await cursor.execute(
                        """
                        INSERT INTO notes (text)
                        VALUES (%s)
                        RETURNING id, text, created_at
                        """,
                        (note.text,),
                    )
                    row = await cursor.fetchone()
                if row is None:
                    raise RuntimeError("the inserted note was not returned")
                created = Note(**row)
                await connection.execute(
                    "SELECT pg_notify(%s, %s)",
                    (EVENT_CHANNEL, str(created.id)),
                )
            return created


        async def event_stream() -> AsyncIterator[str]:
            async with database() as connection:
                await connection.execute(f"LISTEN {EVENT_CHANNEL}")
                yield ": connected\n\n"
                while True:
                    async for notification in connection.notifies(timeout=15):
                        data = json.dumps(
                            {
                                "channel": notification.channel,
                                "payload": notification.payload,
                            }
                        )
                        yield f"event: change\ndata: {data}\n\n"
                    yield ": keepalive\n\n"


        @app.get("/api/events")
        async def events() -> StreamingResponse:
            return StreamingResponse(
                event_stream(),
                media_type="text/event-stream",
                headers={"Cache-Control": "no-cache"},
            )


        @app.get("/", include_in_schema=False)
        async def index() -> FileResponse:
            return FileResponse(DIST / "index.html")


        # Schema generation runs before the first frontend build, so the directory is checked when served instead.
        app.mount(
            "/",
            StaticFiles(directory=DIST, html=True, check_dir=False),
            name="frontend",
        )
      '';

      "app/openapi.py" = ''
        import json

        from .main import app


        if __name__ == "__main__":
            print(json.dumps(app.openapi(), indent=2, sort_keys=True))
      '';

      "index.html" = ''
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="UTF-8" />
            <meta name="viewport" content="width=device-width, initial-scale=1.0" />
            <title>Notes</title>
            <link rel="stylesheet" href="/site.css" />
          </head>
          <body>
            <div id="app"></div>
            <script type="module" src="/src/main.ts"></script>
          </body>
        </html>
      '';

      "package.json" = ''
        {
          "dependencies": {
            "echarts": "${echartsVersion}"
          },
          "devDependencies": {
            "@sveltejs/vite-plugin-svelte": "${vitePluginSvelteVersion}",
            "openapi-typescript": "${openApiTypescriptVersion}",
            "svelte": "${svelteVersion}",
            "svelte-check": "${svelteCheckVersion}",
            "typescript": "${typescriptVersion}",
            "vite": "${viteVersion}"
          },
          "engines": {
            "node": ">=24"
          },
          "name": "site-app",
          "private": true,
          "scripts": {
            "build": "vite build",
            "check": "svelte-check --tsconfig ./tsconfig.json",
            "generate:api": "openapi-typescript openapi.json -o src/api/schema.ts"
          },
          "type": "module",
          "version": "0.1.0"
        }
      '';

      "pyproject.toml" = ''
        [project]
        name = "site-app"
        version = "0.1.0"
        requires-python = ">=3.11"
        dependencies = [
            "fastapi${fastapiConstraint}",
            "psycopg[binary]${psycopgConstraint}",
            "uvicorn${uvicornConstraint}",
        ]

        [tool.uv]
        package = false
      '';

      ".dockerignore" = ''
        .git
        .venv
        dist
        node_modules
        vendor
      '';

      "Dockerfile" = ''
        FROM ${nodeImage} AS node

        FROM ${pythonImage} AS check
        COPY --from=node /usr/local/ /usr/local/
        COPY --from=${uvImage} /uv /usr/local/bin/uv
        ENV UV_PYTHON_DOWNLOADS=never
        WORKDIR /site
        COPY pyproject.toml uv.lock package.json package-lock.json ./
        RUN uv sync --frozen && npm ci
        COPY . .
        RUN bash scripts/check

        FROM check AS build
        RUN uv pip install --python .venv/bin/python --target vendor -r pyproject.toml

        FROM ${pythonImage}
        WORKDIR /site
        COPY --from=build /site/app app
        COPY --from=build /site/dist dist
        COPY --from=build /site/vendor vendor
        COPY --from=build /site/scripts/serve serve
        CMD ["bash", "serve"]
      '';

      "scripts/bootstrap" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."

        uv sync
        npm install
        bash scripts/check
      '';

      "scripts/check" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."

        # A CI job has neither uv nor Node; there the image's build runs this same script.
        if ! command -v uv >/dev/null; then
          exec podman build --target check .
        fi

        ${copyStyle "public"}
        .venv/bin/python -m compileall -q app
        .venv/bin/python -m app.openapi > openapi.json
        npm run generate:api
        npm run check
        npm run build
      '';

      "scripts/develop" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."

        directory="$(mktemp -d /tmp/site-app.XXXXXX)"
        cleanup() {
          if [ -d "$directory/data" ]; then
            pg_ctl --pgdata="$directory/data" --mode=fast stop >/dev/null 2>&1 || true
          fi
          rm -rf "$directory"
        }
        trap cleanup EXIT

        initdb \
          --pgdata="$directory/data" \
          --auth=peer \
          --no-instructions >/dev/null
        mkdir "$directory/socket"
        pg_ctl \
          --pgdata="$directory/data" \
          --log="$directory/postgresql.log" \
          --options="-k $directory/socket -h '''" \
          start >/dev/null

        export PGHOST="$directory/socket"
        export PGDATABASE=postgres

        bash scripts/check

        PORT="$(python3 - <<'PY'
        import socket

        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            print(sock.getsockname()[1])
        PY
        )"
        export PORT
        printf 'development server listening on http://127.0.0.1:%s\n' "$PORT"
        .venv/bin/uvicorn app.main:app --host 127.0.0.1 --port "$PORT"
      '';

      "scripts/push" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."

        bash scripts/check

        staging="$(mktemp -d)"
        trap 'rm -rf "$staging"' EXIT
        name="$(basename "$PWD")"
        tree="$staging/$name"
        mkdir "$tree"

        cp -R app dist "$tree/"
        find "$tree/app" -type d -name __pycache__ -prune -exec rm -rf '{}' +
        install -m 0755 scripts/serve "$tree/serve"
        uv pip install \
          --python .venv/bin/python \
          --target "$tree/vendor" \
          -r pyproject.toml

        site push "$tree" --command 'bash serve' --source "$PWD" "$@"
      '';

      "scripts/serve" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")"

        : "''${SITE_SOCKET:?the public application socket is required}"
        : "''${SITE_AGENT_SOCKET:?the agent application socket is required}"
        if [ "$SITE_SOCKET" = "$SITE_AGENT_SOCKET" ]; then
          printf 'the public and agent sockets must be different\n' >&2
          exit 1
        fi

        export PYTHONPATH="$PWD/vendor''${PYTHONPATH:+:$PYTHONPATH}"
        rm -f -- "$SITE_SOCKET" "$SITE_AGENT_SOCKET"
        web=""
        agent=""
        cleanup() {
          trap - EXIT INT TERM
          if [ -n "$web" ]; then
            kill "$web" "$agent" 2>/dev/null || true
            wait "$web" "$agent" 2>/dev/null || true
          fi
          rm -f -- "$SITE_SOCKET" "$SITE_AGENT_SOCKET"
        }
        trap cleanup EXIT
        trap 'exit 143' TERM
        trap 'exit 130' INT

        python3 -m uvicorn app.main:app --uds "$SITE_SOCKET" &
        web=$!
        python3 -m uvicorn app.agent:app --uds "$SITE_AGENT_SOCKET" &
        agent=$!

        set +e
        wait -n "$web" "$agent"
        status=$?
        set -e
        exit "$status"
      '';

      "src/App.svelte" = ''
        <script lang="ts">
          import { onMount } from "svelte";
          import {
            createNote,
            getViewer,
            listNotes,
            type Note,
            type Viewer,
          } from "./api";
          import Visual from "./lib/Visual.svelte";

          let draft = $state("");
          let error = $state("");
          let notes = $state<Note[]>([]);
          let theme = $state("auto");
          let viewer = $state<Viewer | null>(null);
          let remaining = $derived(1000 - draft.length);

          async function refresh() {
            try {
              [notes, viewer] = await Promise.all([listNotes(), getViewer()]);
              error = "";
            } catch (cause) {
              error = cause instanceof Error ? cause.message : "The request failed";
            }
          }

          async function submit(event: SubmitEvent) {
            event.preventDefault();
            try {
              await createNote({ text: draft });
              draft = "";
              await refresh();
            } catch (cause) {
              error = cause instanceof Error ? cause.message : "The note was not saved";
            }
          }

          function chooseTheme(choice: string) {
            theme = choice;
            if (choice === "auto") {
              document.documentElement.removeAttribute("data-theme");
            } else {
              document.documentElement.setAttribute("data-theme", choice);
            }
            try {
              localStorage.setItem("theme", choice);
            } catch {
              // The selection still applies when browser storage is unavailable.
            }
          }

          onMount(() => {
            try {
              chooseTheme(localStorage.getItem("theme") || "auto");
            } catch {
              chooseTheme("auto");
            }
            void refresh();
            const events = new EventSource("/api/events");
            events.addEventListener("change", () => {
              void refresh();
            });
            return () => events.close();
          });
        </script>

        <header class="bar">
          <span class="name">Notes</span>
          <span class="muted small">
            {#if viewer?.name}
              {viewer.name}
            {:else}
              Anonymous viewer
            {/if}
          </span>
          <div class="seg" role="group" aria-label="Theme">
            {#each ["auto", "light", "dark"] as choice}
              <button
                type="button"
                aria-pressed={theme === choice}
                onclick={() => chooseTheme(choice)}
              >{choice}</button>
            {/each}
          </div>
        </header>

        <div class="shell">
          <nav class="index" aria-label="Page">
            <a href="#write" aria-current="page">Write a note</a>
            <a href="#saved">Saved notes <span class="done">{notes.length}</span></a>
          </nav>
          <main>
            <Visual
              description={{
                kind: "hero",
                label: "Saved notes",
                value: notes.length,
                note: "Kept in this site's own database",
                caption: "Notes survive a later push and disappear with the site.",
              }}
            />

            <section id="write" class="flow">
              <h1>Write a note</h1>
              {#if error}
                <div class="note bad" role="alert">{error}</div>
              {/if}
              <form class="flow" onsubmit={submit}>
                <label class="field" for="note">New note
                  <textarea
                    id="note"
                    bind:value={draft}
                    maxlength="1000"
                    required
                  ></textarea>
                </label>
                <div class="row">
                  <button class="primary" type="submit">Save</button>
                  <small class="muted">{remaining} characters remaining</small>
                </div>
              </form>
            </section>

            <section id="saved" class="flow">
              <h2>Saved notes</h2>
              {#if notes.length === 0}
                <div class="empty"><strong>No notes yet</strong><span>The first saved note appears here.</span></div>
              {:else}
                {#each notes as note (note.id)}
                  <article class="card flow">
                    <p>{note.text}</p>
                    <time class="small muted" datetime={note.created_at}>{note.created_at}</time>
                  </article>
                {/each}
              {/if}
            </section>
          </main>
        </div>
      '';

      "src/api.ts" = ''
        import type { components } from "./api/schema";

        export type Note = components["schemas"]["Note"];
        export type NoteInput = components["schemas"]["NoteInput"];
        export type Viewer = components["schemas"]["Viewer"];

        async function request<T>(path: string, init?: RequestInit): Promise<T> {
          const response = await fetch(path, init);
          if (!response.ok) {
            throw new Error(`Request failed with status ''${response.status}`);
          }
          return (await response.json()) as T;
        }

        export function getViewer(): Promise<Viewer> {
          return request<Viewer>("/api/viewer");
        }

        export function listNotes(): Promise<Note[]> {
          return request<Note[]>("/api/notes");
        }

        export function createNote(note: NoteInput): Promise<Note> {
          return request<Note>("/api/notes", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(note),
          });
        }
      '';

      "src/lib/Visual.svelte" = ''
        <script lang="ts">
          import { onMount } from "svelte";
          import * as echarts from "echarts/core";
          import {
            BarChart,
            CustomChart,
            GraphChart,
            HeatmapChart,
            LineChart,
            ScatterChart,
          } from "echarts/charts";
          import {
            AriaComponent,
            GridComponent,
            LegendComponent,
            MarkLineComponent,
            TitleComponent,
            TooltipComponent,
            VisualMapComponent,
          } from "echarts/components";
          import { LabelLayout } from "echarts/features";
          import { SVGRenderer } from "echarts/renderers";

          type Cell = string | number | null;
          type Series = { name: string; values: (number | null)[] };
          type Description = {
            kind: string;
            caption: string;
            [key: string]: any;
          };
          type Palette = {
            categorical: string[];
            sequential: string[];
            negative: string;
            middle: string;
            positive: string;
            other: string;
            grid: string;
            axis: string;
            text: string;
            muted: string;
          };

          echarts.use([
            AriaComponent,
            BarChart,
            CustomChart,
            GraphChart,
            GridComponent,
            HeatmapChart,
            LabelLayout,
            LegendComponent,
            LineChart,
            MarkLineComponent,
            ScatterChart,
            SVGRenderer,
            TitleComponent,
            TooltipComponent,
            VisualMapComponent,
          ]);

          // Descriptions select this renderer by name; no function arrives with the data.
          echarts.registerCustomSeries("site-dumbbell", (params: any, api: any) => {
            const start = api.coord([api.value(1), api.value(0)]);
            const end = api.coord([api.value(2), api.value(0)]);
            return {
              type: "group",
              children: [
                {
                  type: "line",
                  shape: { x1: start[0], y1: start[1], x2: end[0], y2: end[1] },
                  style: api.style({ stroke: params.itemPayload.line, lineWidth: 3 }),
                },
                {
                  type: "circle",
                  shape: { cx: start[0], cy: start[1], r: 6 },
                  style: api.style({ fill: params.itemPayload.start }),
                },
                {
                  type: "circle",
                  shape: { cx: end[0], cy: end[1], r: 6 },
                  style: api.style({ fill: params.itemPayload.end }),
                },
              ],
            };
          });

          let { description }: { description: Description } = $props();
          let plot: HTMLDivElement;
          let chart: echarts.EChartsType | undefined;
          let frame = $state(0);
          let parameterValues = $state<Record<string, number>>({});
          let themeRevision = $state(0);

          const domKinds = new Set([
            "hero",
            "meter",
            "meters",
            "segmented",
            "stat",
            "stats",
            "table",
          ]);

          function token(name: string): string {
            return getComputedStyle(document.documentElement).getPropertyValue(name).trim();
          }

          function palette(): Palette {
            themeRevision;
            return {
              categorical: Array.from({ length: 8 }, (_, index) => token("--viz-" + (index + 1))),
              sequential: Array.from({ length: 7 }, (_, index) => token("--viz-seq-" + (index + 1))),
              negative: token("--viz-neg"),
              middle: token("--viz-mid"),
              positive: token("--viz-pos"),
              other: token("--viz-other"),
              grid: token("--viz-grid"),
              axis: token("--viz-axis"),
              text: token("--text"),
              muted: token("--muted"),
            };
          }

          function foldSeries(series: Series[]): Series[] {
            if (series.length <= 8) return series;
            const rest = series.slice(7);
            return [
              ...series.slice(0, 7),
              {
                name: "Other",
                values: rest[0].values.map((_, index) =>
                  rest.reduce((sum, item) => sum + (item.values[index] ?? 0), 0),
                ),
              },
            ];
          }

          function baseOption(description: Description, colours: Palette): any {
            return {
              animation: false,
              aria: { show: true, description: description.caption },
              backgroundColor: "transparent",
              color: colours.categorical,
              textStyle: { color: colours.text, fontFamily: "Inter, sans-serif" },
              tooltip: { confine: true, trigger: "item" },
            };
          }

          function categoryAxis(labels: Cell[], colours: Palette, horizontal = false): any {
            return {
              type: "category",
              data: labels,
              axisLabel: { color: colours.muted },
              axisLine: { lineStyle: { color: colours.axis } },
              axisTick: { lineStyle: { color: colours.axis } },
              name: horizontal ? undefined : description.xName,
            };
          }

          function valueAxis(colours: Palette, name?: string): any {
            return {
              type: "value",
              name,
              axisLabel: { color: colours.muted },
              axisLine: { lineStyle: { color: colours.axis } },
              splitLine: { lineStyle: { color: colours.grid } },
            };
          }

          function cartesian(description: Description, colours: Palette): any {
            const horizontal = ["bar", "diverging-bar", "diverging-stacked", "ranked"].includes(description.kind);
            const line = ["area", "diverging-line", "line", "multi-line"].includes(description.kind);
            let series = foldSeries(description.series ?? []);
            let labels = [...(description.labels ?? [])];
            if (description.kind === "ranked" && series[0]) {
              const order = labels.map((label, index) => ({ label, index }))
                .sort((a, b) => (series[0].values[b.index] ?? 0) - (series[0].values[a.index] ?? 0));
              labels = order.map((item) => item.label);
              series = series.map((item) => ({
                ...item,
                values: order.map((entry) => item.values[entry.index]),
              }));
            }
            const emphasis = description.emphasis ?? -1;
            const option = baseOption(description, colours);
            option.grid = { bottom: 44, containLabel: true, left: 48, right: 28, top: series.length > 1 ? 48 : 24 };
            option.legend = series.length > 1 ? { textStyle: { color: colours.muted }, top: 4 } : undefined;
            option.tooltip = { confine: true, trigger: "axis" };
            option.xAxis = horizontal ? valueAxis(colours, description.xName) : categoryAxis(labels, colours);
            option.yAxis = horizontal ? categoryAxis(labels, colours, true) : valueAxis(colours, description.yName);
            option.series = series.map((item, index) => {
              const diverging = description.kind.startsWith("diverging");
              const result: any = {
                name: item.name,
                type: line ? "line" : "bar",
                data: item.values.map((value) =>
                  description.kind === "diverging-bar" || description.kind === "diverging-stacked"
                    ? {
                        value,
                        itemStyle: { color: (value ?? 0) < (description.baseline ?? 0) ? colours.negative : colours.positive },
                      }
                    : value,
                ),
                itemStyle: {
                  color: description.kind === "emphasis"
                    ? index === emphasis ? colours.categorical[0] : colours.other
                    : description.kind === "diverging-line"
                      ? undefined
                      : colours.categorical[index],
                },
              };
              if (description.kind === "area") result.areaStyle = { opacity: 0.25 };
              if (description.kind === "grouped" || description.kind === "stacked" || description.kind === "diverging-stacked") {
                result.type = "bar";
              }
              if (description.kind === "stacked" || description.kind === "diverging-stacked") result.stack = "total";
              if (description.kind === "histogram") {
                result.type = "bar";
                result.barCategoryGap = "2%";
              }
              if (line) {
                result.showSymbol = true;
                result.endLabel = series.length <= 4
                  ? { color: colours.text, formatter: item.name, show: true }
                  : { show: false };
                result.labelLayout = { hideOverlap: true };
              }
              if (diverging) {
                result.markLine = {
                  symbol: "none",
                  label: { color: colours.muted, formatter: String(description.baseline ?? 0) },
                  lineStyle: { color: colours.axis },
                  data: [{ [horizontal ? "xAxis" : "yAxis"]: description.baseline ?? 0 }],
                };
              }
              return result;
            });
            if (description.kind === "diverging-line") {
              option.visualMap = {
                show: false,
                dimension: 1,
                pieces: [
                  { lt: description.baseline ?? 0, color: colours.negative },
                  { gte: description.baseline ?? 0, color: colours.positive },
                ],
              };
            }
            return option;
          }

          function heatmapOption(description: Description, colours: Palette): any {
            const values = (description.values ?? []).map((row: any[]) => row[2]).filter((value: any) => value !== null);
            const option = baseOption(description, colours);
            option.grid = { bottom: 40, containLabel: true, left: 60, right: 24, top: 24 };
            option.xAxis = categoryAxis(description.x ?? [], colours);
            option.yAxis = categoryAxis(description.y ?? [], colours, true);
            option.visualMap = {
              show: false,
              min: Math.min(...values),
              max: Math.max(...values),
              inRange: { color: colours.sequential },
            };
            option.series = [{
              type: "heatmap",
              data: description.values ?? [],
              label: { color: colours.text, show: true },
              itemStyle: { borderColor: token("--panel"), borderWidth: 2 },
            }];
            return option;
          }

          function pointsOption(description: Description, colours: Palette): any {
            const numberLine = description.kind === "number-line";
            const bubble = description.kind === "bubble";
            const names = [...new Set((description.points ?? []).map((point: any) => point.group ?? point.series ?? "Points"))];
            const groups = names.length <= 3 ? names : [...names.slice(0, 2), "Other"];
            const groupFor = (point: any) => {
              const name = point.group ?? point.series ?? "Points";
              return names.length <= 3 || names.indexOf(name) < 2 ? name : "Other";
            };
            const option = baseOption(description, colours);
            option.grid = { bottom: 48, containLabel: true, left: numberLine ? 40 : 56, right: 32, top: 32 };
            option.xAxis = {
              ...valueAxis(colours, description.xName),
              min: description.min,
              max: description.max,
            };
            option.yAxis = numberLine
              ? { type: "value", min: -1, max: 1, show: false }
              : valueAxis(colours, description.yName);
            option.legend = groups.length > 1 ? { textStyle: { color: colours.muted } } : undefined;
            option.series = groups.map((group, index) => ({
              name: group,
              type: "scatter",
              data: (description.points ?? []).filter((point: any) => groupFor(point) === group).map((point: any) => [
                point.x,
                numberLine ? 0 : point.y,
                point.size,
                point.label ?? point.name ?? "",
              ]),
              symbolSize: bubble
                ? (data: any[]) => Math.max(8, Math.sqrt(data[2] ?? 0) * 2)
                : 12,
              itemStyle: { color: colours.categorical[index] },
              label: numberLine ? { color: colours.text, formatter: (params: any) => params.data[3], position: "top", show: true } : undefined,
            }));
            option.tooltip.formatter = (params: any) => {
              const data = params.data;
              return [data[3], "x: " + data[0], numberLine ? null : "y: " + data[1], bubble ? "size: " + data[2] : null]
                .filter(Boolean).join("<br>");
            };
            return option;
          }

          function dumbbellOption(description: Description, colours: Palette): any {
            const option = baseOption(description, colours);
            option.grid = { bottom: 44, containLabel: true, left: 64, right: 32, top: 24 };
            option.xAxis = valueAxis(colours);
            option.yAxis = categoryAxis(description.labels ?? [], colours, true);
            option.series = [{
              type: "custom",
              renderItem: "site-dumbbell",
              data: (description.labels ?? []).map((_: Cell, index: number) => [
                index,
                description.start[index],
                description.end[index],
              ]),
              itemPayload: { start: colours.categorical[0], end: colours.categorical[1], line: colours.other },
            }];
            option.tooltip.formatter = (params: any) =>
              description.labels[params.dataIndex] + "<br>" +
              (description.startName ?? "Start") + ": " + params.data[1] + "<br>" +
              (description.endName ?? "End") + ": " + params.data[2];
            return option;
          }

          function multiplesOption(description: Description, colours: Palette): any {
            const panels = description.panels ?? [];
            const option = baseOption(description, colours);
            option.title = panels.map((panel: any, index: number) => ({
              text: panel.name,
              left: index % 2 === 0 ? "25%" : "75%",
              top: Math.floor(index / 2) * (90 / Math.ceil(panels.length / 2)) + 2 + "%",
              textAlign: "center",
              textStyle: { color: colours.text, fontSize: 13 },
            }));
            option.grid = panels.map((_: any, index: number) => ({
              left: index % 2 === 0 ? "6%" : "56%",
              right: index % 2 === 0 ? "50%" : "4%",
              top: Math.floor(index / 2) * (90 / Math.ceil(panels.length / 2)) + 8 + "%",
              height: 70 / Math.ceil(panels.length / 2) + "%",
              containLabel: true,
            }));
            option.xAxis = panels.map((panel: any, index: number) => ({
              ...categoryAxis(panel.labels, colours),
              gridIndex: index,
            }));
            option.yAxis = panels.map((_: any, index: number) => ({
              ...valueAxis(colours),
              gridIndex: index,
            }));
            option.series = panels.flatMap((panel: any, panelIndex: number) =>
              foldSeries(panel.series ?? []).map((series, seriesIndex) => ({
                name: panel.name + " · " + series.name,
                type: panel.chart === "column" ? "bar" : "line",
                areaStyle: panel.chart === "area" ? { opacity: 0.25 } : undefined,
                data: series.values,
                xAxisIndex: panelIndex,
                yAxisIndex: panelIndex,
                itemStyle: { color: colours.categorical[seriesIndex] },
              })),
            );
            option.tooltip = { confine: true, trigger: "axis" };
            return option;
          }

          function functionOption(description: Description, colours: Palette): any {
            const minimum = description.x.min;
            const maximum = description.x.max;
            const points = Array.from({ length: 81 }, (_, index) => {
              const x = minimum + (maximum - minimum) * index / 80;
              const y = description.terms.reduce((sum: number, term: any) => {
                const coefficient = parameterValues[term.parameter] ??
                  description.parameters.find((parameter: any) => parameter.name === term.parameter)?.value ?? 0;
                return sum + coefficient * Math.pow(x, term.power);
              }, 0);
              return [x, y];
            });
            return cartesian({
              ...description,
              kind: "line",
              labels: points.map((point) => point[0]),
              series: [{ name: "y", values: points.map((point) => point[1]) }],
            }, colours);
          }

          function diagramOption(description: Description, colours: Palette): any {
            const groups = [...new Set((description.nodes ?? []).map((node: any) => node.group ?? "Part"))];
            const option = baseOption(description, colours);
            option.series = [{
              type: "graph",
              layout: "none",
              left: 20,
              right: 20,
              top: 20,
              bottom: 20,
              roam: false,
              categories: groups.map((name) => ({ name })),
              data: (description.nodes ?? []).map((node: any) => ({
                ...node,
                name: node.label,
                category: groups.indexOf(node.group ?? "Part"),
                symbolSize: 42,
                label: { color: colours.text, position: "bottom", show: true },
              })),
              links: (description.edges ?? []).map((edge: any) => ({
                source: edge.from,
                target: edge.to,
                label: edge.label,
                value: edge.label,
              })),
              edgeSymbol: ["none", "arrow"],
              edgeSymbolSize: [0, 12],
              edgeLabel: {
                color: colours.muted,
                formatter: (params: any) => params.data.label,
                show: true,
              },
              lineStyle: { color: colours.muted, curveness: 0.08, width: 2 },
            }];
            option.tooltip.formatter = (params: any) =>
              params.dataType === "edge" ? params.data.value : params.data.label ?? params.name;
            return option;
          }

          function chartOption(description: Description, colours: Palette): any {
            if (description.kind === "function") return functionOption(description, colours);
            if (description.kind === "run") {
              const current = description.frames[Math.min(frame, description.frames.length - 1)];
              return cartesian({ ...description, ...current, kind: description.chart }, colours);
            }
            if (description.kind === "heatmap") return heatmapOption(description, colours);
            if (["bubble", "number-line", "scatter"].includes(description.kind)) return pointsOption(description, colours);
            if (description.kind === "dumbbell") return dumbbellOption(description, colours);
            if (description.kind === "small-multiples") return multiplesOption(description, colours);
            if (description.kind === "diagram") return diagramOption(description, colours);
            return cartesian(description, colours);
          }

          function commonTable(description: Description): { columns: string[]; rows: Cell[][] } {
            const series = description.series ?? [];
            return {
              columns: [description.xName ?? "Label", ...series.map((item: Series) => item.name)],
              rows: (description.labels ?? []).map((label: Cell, index: number) => [
                label,
                ...series.map((item: Series) => item.values[index] ?? null),
              ]),
            };
          }

          function tableFor(description: Description): { columns: string[]; rows: Cell[][] } {
            if (["column", "bar", "ranked", "histogram", "line", "area", "multi-line", "grouped", "stacked", "emphasis", "diverging-bar", "diverging-line", "diverging-stacked"].includes(description.kind)) {
              return commonTable(description);
            }
            if (description.kind === "table") return { columns: description.columns, rows: description.rows };
            if (["stat", "hero", "meter"].includes(description.kind)) {
              return { columns: ["Label", "Value", ...(description.kind === "meter" ? ["Maximum"] : [])], rows: [[description.label, description.value, ...(description.kind === "meter" ? [description.max] : [])]] };
            }
            if (description.kind === "stats") {
              return { columns: ["Label", "Value", "Note"], rows: description.tiles.map((tile: any) => [tile.label, tile.value, tile.note ?? null]) };
            }
            if (description.kind === "meters") {
              return { columns: ["Label", "Value", "Maximum"], rows: description.items.map((item: any) => [item.label, item.value, item.max]) };
            }
            if (description.kind === "segmented") {
              return { columns: ["Segment", "Value"], rows: foldedSegments(description).map((item: any) => [item.label, item.value]) };
            }
            if (description.kind === "heatmap") {
              return {
                columns: [description.xName ?? "x", description.yName ?? "y", "Value"],
                rows: (description.values ?? []).filter((row: any[]) => row[2] !== null).map((row: any[]) => [description.x[row[0]], description.y[row[1]], row[2]]),
              };
            }
            if (description.kind === "dumbbell") {
              return {
                columns: ["Label", description.startName ?? "Start", description.endName ?? "End", "Change"],
                rows: description.labels.map((label: Cell, index: number) => [label, description.start[index], description.end[index], description.end[index] - description.start[index]]),
              };
            }
            if (["bubble", "scatter"].includes(description.kind)) {
              return { columns: ["Name", "Group", "x", "y", "Size"], rows: description.points.map((point: any) => [point.name ?? null, point.series ?? null, point.x, point.y, point.size ?? null]) };
            }
            if (description.kind === "number-line") {
              return { columns: ["Label", "Group", "x"], rows: description.points.map((point: any) => [point.label, point.group ?? null, point.x]) };
            }
            if (description.kind === "small-multiples") {
              const columns = ["Panel", "Label", "Series", "Value"];
              const rows = description.panels.flatMap((panel: any) => panel.labels.flatMap((label: Cell, index: number) =>
                panel.series.map((series: Series) => [panel.name, label, series.name, series.values[index] ?? null]),
              ));
              return { columns, rows };
            }
            if (description.kind === "function") {
              const option = functionOption(description, palette());
              return commonTable({ ...description, labels: option.xAxis.data, series: option.series.map((item: any) => ({ name: item.name, values: item.data })) });
            }
            if (description.kind === "run") {
              return {
                columns: ["Frame", "Label", "Series", "Value"],
                rows: description.frames.flatMap((item: any) => item.labels.flatMap((label: Cell, index: number) =>
                  item.series.map((series: Series) => [item.label, label, series.name, series.values[index] ?? null]),
                )),
              };
            }
            if (description.kind === "diagram") {
              return {
                columns: ["Kind", "From", "To", "Label"],
                rows: [
                  ...description.nodes.map((node: any) => ["Node", node.id, null, node.label]),
                  ...description.edges.map((edge: any) => ["Edge", edge.from, edge.to, edge.label]),
                ],
              };
            }
            return { columns: [], rows: [] };
          }

          function foldedSegments(description: Description): { label: string; value: number }[] {
            const segments = description.segments ?? [];
            if (segments.length <= 8) return segments;
            return [
              ...segments.slice(0, 7),
              { label: "Other", value: segments.slice(7).reduce((sum: number, item: any) => sum + item.value, 0) },
            ];
          }

          function sparkPoints(values: number[]): string {
            if (values.length === 0) return "";
            const minimum = Math.min(...values);
            const maximum = Math.max(...values);
            const spread = maximum - minimum || 1;
            return values.map((value, index) => {
              const x = values.length === 1 ? 60 : index * 120 / (values.length - 1);
              const y = 28 - (value - minimum) * 24 / spread;
              return x.toFixed(1) + "," + y.toFixed(1);
            }).join(" ");
          }

          let data = $derived(tableFor(description));
          let segments = $derived(foldedSegments(description));

          $effect(() => {
            const current = description;
            const revision = themeRevision;
            const parameters = { ...parameterValues };
            const currentFrame = frame;
            void revision;
            void parameters;
            void currentFrame;
            if (!plot || domKinds.has(current.kind)) {
              chart?.dispose();
              chart = undefined;
              return;
            }
            chart ??= echarts.init(plot, undefined, { renderer: "svg" });
            chart.setOption(chartOption(current, palette()), true);
          });

          onMount(() => {
            const attributes = new MutationObserver(() => themeRevision += 1);
            attributes.observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
            const media = window.matchMedia("(prefers-color-scheme: dark)");
            const recolour = () => themeRevision += 1;
            media.addEventListener("change", recolour);
            const resize = new ResizeObserver(() => chart?.resize());
            if (plot) resize.observe(plot);
            return () => {
              attributes.disconnect();
              media.removeEventListener("change", recolour);
              resize.disconnect();
              chart?.dispose();
            };
          });
        </script>

        <figure class="viz">
          {#if description.kind === "function"}
            <div class="controls">
              {#each description.parameters as parameter}
                <label>{parameter.name}
                  <input
                    type="range"
                    min={parameter.min}
                    max={parameter.max}
                    step={parameter.step}
                    value={parameterValues[parameter.name] ?? parameter.value}
                    oninput={(event) => parameterValues[parameter.name] = Number(event.currentTarget.value)}
                  />
                  <span class="num">{parameterValues[parameter.name] ?? parameter.value}</span>
                </label>
              {/each}
            </div>
          {:else if description.kind === "run"}
            <div class="controls">
              <input
                aria-label="Frame"
                type="range"
                min="0"
                max={description.frames.length - 1}
                bind:value={frame}
              />
              <span>{description.frames[Math.min(frame, description.frames.length - 1)]?.label}</span>
            </div>
          {/if}

          {#if !domKinds.has(description.kind)}
            <div class:wide={description.kind === "small-multiples"} class="plot" bind:this={plot}></div>
          {:else if description.kind === "stat" || description.kind === "hero"}
            <div class:hero={description.kind === "hero"} class="tile">
              <span class="label">{description.label}</span>
              <strong class="num">{description.value}</strong>
              {#if description.spark}
                <svg viewBox="0 0 120 32" role="img" aria-label="Trend">
                  <polyline points={sparkPoints(description.spark)} style="fill:none;stroke:var(--viz-1);stroke-width:2" />
                </svg>
              {/if}
              {#if description.note}<span class="small muted">{description.note}</span>{/if}
            </div>
          {:else if description.kind === "stats"}
            <div class="tiles">
              {#each description.tiles as tile}
                <div class="tile">
                  <span class="label">{tile.label}</span>
                  <strong class="num">{tile.value}</strong>
                  {#if tile.spark}
                    <svg viewBox="0 0 120 32" role="img" aria-label={"Trend for " + tile.label}>
                      <polyline points={sparkPoints(tile.spark)} style="fill:none;stroke:var(--viz-1);stroke-width:2" />
                      {#each tile.spark as value, index}
                        <circle cx={sparkPoints(tile.spark).split(" ")[index].split(",")[0]} cy={sparkPoints(tile.spark).split(" ")[index].split(",")[1]} r="4" fill="transparent" tabindex="0">
                          <title>{tile.label}: {value}</title>
                        </circle>
                      {/each}
                    </svg>
                  {/if}
                  {#if tile.note}<span class="small muted">{tile.note}</span>{/if}
                </div>
              {/each}
            </div>
          {:else if description.kind === "meter"}
            <div class="meter-block" tabindex="0" title={description.label + ": " + description.value + " of " + description.max}>
              <div class="row"><span>{description.label}</span><span class="num">{description.value} / {description.max}</span></div>
              <div class="meter"><span style:width={Math.min(100, Math.max(0, description.value * 100 / description.max)) + "%"}></span></div>
              {#if description.note}<span class="small muted">{description.note}</span>{/if}
            </div>
          {:else if description.kind === "meters"}
            <div class="meter-list">
              {#each description.items as item}
                <div class="meter-block" tabindex="0" title={item.label + ": " + item.value + " of " + item.max}>
                  <div class="row"><span>{item.label}</span><span class="num">{item.value} / {item.max}</span></div>
                  <div class="meter"><span style:width={Math.min(100, Math.max(0, item.value * 100 / item.max)) + "%"}></span></div>
                  {#if item.note}<span class="small muted">{item.note}</span>{/if}
                </div>
              {/each}
            </div>
          {:else if description.kind === "segmented"}
            <div class="segmented" role="img" aria-label={description.caption}>
              {#each segments as segment, index}
                <div
                  class="segment"
                  tabindex="0"
                  title={segment.label + ": " + segment.value}
                  style:flex-grow={segment.value}
                  style:background={"var(--viz-" + (index + 1) + ")"}
                ><span>{segment.label}: {segment.value}</span></div>
              {/each}
            </div>
          {:else if description.kind === "table"}
            <div class="table-wrap"><table>
              <thead><tr>{#each description.columns as column}<th>{column}</th>{/each}</tr></thead>
              <tbody>{#each description.rows as row}<tr>{#each row as cell}<td class:num={typeof cell === "number"}>{cell ?? "—"}</td>{/each}</tr>{/each}</tbody>
            </table></div>
          {/if}

          <figcaption>{description.caption}</figcaption>
          {#if description.kind !== "table"}
            <details>
              <summary>Show the data</summary>
              <div class="table-wrap"><table>
                <thead><tr>{#each data.columns as column}<th>{column}</th>{/each}</tr></thead>
                <tbody>{#each data.rows as row}<tr>{#each row as cell}<td class:num={typeof cell === "number"}>{cell ?? "—"}</td>{/each}</tr>{/each}</tbody>
              </table></div>
            </details>
          {/if}
        </figure>

        <style>
          .controls { display: flex; flex-wrap: wrap; gap: var(--space-3); align-items: center; font-size: var(--step--1); }
          .controls label { display: flex; gap: var(--space-2); align-items: center; }
          .plot { width: 100%; height: 320px; }
          .plot.wide { height: 440px; }
          .tile { display: grid; gap: var(--space-1); align-content: start; }
          .tile strong { font: 650 var(--step-3)/1.1 var(--head); }
          .tile.hero strong { font-size: var(--step-4); }
          .tile svg { width: 100%; max-width: 160px; height: 32px; }
          .meter-block { display: grid; gap: var(--space-2); }
          .meter-block .row { justify-content: space-between; }
          .meter-list { display: grid; gap: var(--space-4); }
          .segmented { display: flex; flex-direction: column; width: 48px; height: 280px; overflow: visible; border-radius: var(--radius-sm); }
          .segment { position: relative; min-height: 2px; }
          .segment span { display: none; position: absolute; left: 58px; z-index: 2; width: max-content; max-width: 260px; padding: 4px 8px; border-radius: var(--radius-sm); background: var(--text); color: var(--bg); font-size: var(--step--1); }
          .segment:hover span, .segment:focus span { display: block; }
        </style>
      '';

      "src/main.ts" = ''
        import { mount } from "svelte";
        import App from "./App.svelte";

        const target = document.getElementById("app");
        if (!target) {
          throw new Error("the application mount point is missing");
        }

        export default mount(App, { target });
      '';

      "svelte.config.js" = ''
        import { vitePreprocess } from "@sveltejs/vite-plugin-svelte";

        export default {
          preprocess: vitePreprocess({ script: true }),
        };
      '';

      "tsconfig.json" = ''
        {
          "compilerOptions": {
            "isolatedModules": true,
            "module": "ESNext",
            "moduleResolution": "bundler",
            "noEmit": true,
            "skipLibCheck": true,
            "strict": true,
            "target": "ES2022",
            "types": ["vite/client"],
            "verbatimModuleSyntax": true
          },
          "include": [
            "src/**/*.ts",
            "src/**/*.svelte",
            "vite.config.ts"
          ]
        }
      '';

      "vite.config.ts" = ''
        import { defineConfig } from "vite";
        import { svelte } from "@sveltejs/vite-plugin-svelte";

        export default defineConfig({
          plugins: [svelte()],
        });
      '';
    };
  };

  small = makeTemplate {
    flakePackages = "[ python3 ]";
    repositoryFiles = {
      ".gitignore" = ''
        .envrc
        *.pyc
        __pycache__/
      '';

      "AGENTS.md" = ''
        # Project

        Repository instructions, documentation and skills live here. Box and workflow configuration stays in the enclosing
        workspace.

        ## Small site

        Keep this form for a page of roughly 300 lines or fewer. It has one HTML file and a standard-library Python server,
        with no frontend dependencies or build step. Move to the full application form when typed API schemas, a frontend
        component tree, declarative visuals, PostgreSQL or live updates become real requirements.

        ${designRules}

        The proxy supplies `X-Site-Account-Number` and `X-Site-Account-Name`. They are absent for an anonymous viewer of a
        public site and during local development. Do not add another account system or treat either header as
        application-managed authentication.

        On a hosted launch, `server.py` serves the public application only on `$SITE_SOCKET` and its agent-only routes only on
        `$SITE_AGENT_SOCKET`. It binds no TCP or UDP listener. Arrival on the agent socket is the only proof of an agent
        request; a same-machine caller, a header or a public-socket request proves nothing. `scripts/develop` deliberately uses
        a loopback TCP port for local development instead.

        ## Learnings
      '';

      "README.md" = ''
        # Small site

        One HTML page, the shared stylesheet and a standard-library Python server. There is no dependency installation or
        frontend build.

        From the repository directory:

        ```sh
        bash scripts/bootstrap
        bash scripts/check
        bash scripts/develop
        ```

        `bootstrap` and `check` copy the shared style from the installed site skill. Commit the copies: CI has no
        skill to copy from. `check` also compiles the server.
        `develop` serves only the public page on an available loopback TCP port. Python comes from the workspace flake.

        Publish with:

        ```sh
        bash scripts/push
        ```

        The push script copies only the page, stylesheet, fonts and server into a staging tree. The repository directory's
        name remains the site's name. On the sites box, `server.py` serves public HTTP on `$SITE_SOCKET` and agent-only HTTP
        on `$SITE_AGENT_SOCKET`, without opening a network listener. It removes stale socket files before binding and cleans
        both up on termination. The viewer endpoint returns the account number and name supplied by the sites login, or null
        values for an anonymous public viewer.
      '';

      "index.html" = ''
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="UTF-8" />
            <meta name="viewport" content="width=device-width, initial-scale=1.0" />
            <title>Site</title>
            <link rel="stylesheet" href="/site.css" />
          </head>
          <body>
            <main>
              <header>
                <h1>Site</h1>
                <p id="viewer">Checking the viewer…</p>
              </header>
              <section>
                <h2>It works</h2>
                <p>This page is served without a build step.</p>
              </section>
            </main>
            <script type="module">
              const output = document.getElementById("viewer");
              try {
                const response = await fetch("/api/viewer");
                if (!response.ok) {
                  throw new Error("viewer request failed");
                }
                const viewer = await response.json();
                output.textContent = viewer.name
                  ? `Signed in as ''${viewer.name}.`
                  : "Viewing anonymously.";
              } catch {
                output.textContent = "The viewer could not be determined.";
              }
            </script>
          </body>
        </html>
      '';

      "Dockerfile" = ''
        FROM ${pythonImage}
        WORKDIR /site
        COPY index.html server.py site.css ./
        COPY fonts fonts
        CMD ["python3", "server.py"]
      '';

      "scripts/bootstrap" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."
        bash scripts/check
      '';

      "scripts/check" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."

        ${copyStyle "."}
        python3 -m py_compile server.py
      '';

      "scripts/develop" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."

        bash scripts/check
        unset SITE_SOCKET SITE_AGENT_SOCKET
        PORT="$(python3 - <<'PY'
        import socket

        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            print(sock.getsockname()[1])
        PY
        )"
        export PORT
        printf 'development server listening on http://127.0.0.1:%s\n' "$PORT"
        python3 server.py
      '';

      "scripts/push" = ''
        set -euo pipefail
        cd -- "$(dirname -- "$0")/.."

        bash scripts/check

        staging="$(mktemp -d)"
        trap 'rm -rf "$staging"' EXIT
        name="$(basename "$PWD")"
        tree="$staging/$name"
        mkdir "$tree"
        cp index.html server.py site.css "$tree/"
        cp -R fonts "$tree/"

        site push "$tree" --command 'python3 server.py' --source "$PWD" "$@"
      '';

      "server.py" = ''
        import json
        import os
        import signal
        import socketserver
        import threading
        from functools import partial
        from http.server import (
            BaseHTTPRequestHandler,
            SimpleHTTPRequestHandler,
            ThreadingHTTPServer,
        )
        from pathlib import Path

        ROOT = Path(__file__).resolve().parent
        ACCOUNT_HEADER = "X-Site-Account-Number"
        NAME_HEADER = "X-Site-Account-Name"


        class SiteServer(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
            # A stop must not wait for a wedged client thread.
            daemon_threads = True


        class Handler(SimpleHTTPRequestHandler):
            def address_string(self) -> str:
                # Unix clients have a path or an empty string, not a host/port pair.
                if isinstance(self.client_address, tuple):
                    return str(self.client_address[0])
                return self.client_address or "unix"

            def do_GET(self) -> None:
                path = self.path.split("?", 1)[0]
                if path.startswith("/api/agent/"):
                    self.send_error(404)
                    return
                if path != "/api/viewer":
                    super().do_GET()
                    return

                body = json.dumps(
                    {
                        "account": self.headers.get(ACCOUNT_HEADER),
                        "name": self.headers.get(NAME_HEADER),
                    }
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)


        class AgentHandler(BaseHTTPRequestHandler):
            def address_string(self) -> str:
                return self.client_address or "unix"

            def do_GET(self) -> None:
                if self.path.split("?", 1)[0] != "/api/agent/status":
                    self.send_error(404)
                    return
                body = json.dumps(
                    {"site": os.environ.get("SITE_NAME"), "ready": True}
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)


        def unix_server(path: str, handler: type[BaseHTTPRequestHandler]) -> SiteServer:
            # socketserver does not unlink a Unix socket on close or before bind.
            if os.path.lexists(path):
                os.unlink(path)
            return SiteServer(path, handler)


        def serve_hosted() -> None:
            public_path = os.environ["SITE_SOCKET"]
            agent_path = os.environ["SITE_AGENT_SOCKET"]
            if public_path == agent_path:
                raise ValueError("the public and agent sockets must be different")

            public = unix_server(
                public_path,
                partial(Handler, directory=str(ROOT)),
            )
            try:
                agent = unix_server(agent_path, AgentHandler)
            except Exception:
                public.server_close()
                os.unlink(public_path)
                raise
            servers = [public, agent]
            stopping = False

            def stop(_signum: int, _frame: object) -> None:
                nonlocal stopping
                if stopping:
                    return
                stopping = True
                for server in servers:
                    # shutdown() must run outside the thread running serve_forever().
                    threading.Thread(target=server.shutdown, daemon=True).start()

            signal.signal(signal.SIGTERM, stop)
            signal.signal(signal.SIGINT, stop)
            threads = [
                threading.Thread(target=server.serve_forever, daemon=True)
                for server in servers
            ]
            try:
                for thread in threads:
                    thread.start()
                for thread in threads:
                    thread.join()
            finally:
                for server in servers:
                    server.server_close()
                for path in [public_path, agent_path]:
                    if os.path.lexists(path):
                        os.unlink(path)


        def serve_development() -> None:
            server = ThreadingHTTPServer(
                ("127.0.0.1", int(os.environ["PORT"])),
                partial(Handler, directory=str(ROOT)),
            )
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass
            finally:
                server.server_close()


        if __name__ == "__main__":
            if "SITE_SOCKET" in os.environ or "SITE_AGENT_SOCKET" in os.environ:
                serve_hosted()
            else:
                serve_development()
      '';
    };
  };
}
