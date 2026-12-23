let
  simpleFlake = packages: ''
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
            packages = with pkgs; ${packages};
          };
        };
    }
  '';

  languageTemplate = packages: {
    directories = [ ];
    files = {
      ".envrc" = "use flake\n";
      ".gitignore" = ".envrc\n";
      "flake.nix" = simpleFlake packages;
    };
    links = { };
  };

  ciDocumentation = ''
    # Project CI

    Run the repository's checks with:

    ```sh
    bash scripts/check
    ```

    Both starter workflows run that entry point for every pull request and every push to `main`. Add the project's
    checks to that script as it gains them. A push to `main` builds the root `Dockerfile`, which the site
    templates bring and any other project adds, and deploys the repository's kept site. A same-repository pull request labelled `preview` deploys `<project>-pr<number>` and receives a comment
    with its address. Removing that label or closing the pull request removes the preview. Fork pull requests receive
    checks but no deployment credentials.

    Configure these repository variables before enabling deployment:

    | Variable | Forge | Value |
    |---|---|---|
    | `CI_JOB_IMAGE` | GitHub | A digest-pinned job image containing Git, Python 3, OpenSSH and Podman. Every GitHub job requires a job container. |
    | `CI_RUNS_ON` | Forgejo | One label from the CI host's `homelab.projectCi.forgejoLabels`; its image must contain the same tools. |
    | `SITE_DOMAIN` | Both | The agent-sites domain used in preview addresses, without a scheme. |
    | `SITE_HOST` | Both | The sites box's public SSH address. |
    | `SITE_HOST_KEY` | Both | The sites box's complete SSH host public key. |
    | `SITE_PORT` | Both | The sites box's SSH port. |

    Store a dedicated, unencrypted Ed25519 private key as the repository CI secret `SITE_DEPLOY_KEY`. Register only its
    public half in `homelab.agentSites.deployKeys`, scoped to this repository and its owner. The client derives the
    deployment's owner from that key; it does not use a person's box key.

    Deployment builds exactly one image with Podman, saves it as a Docker archive and streams it directly to the sites
    box. No registry or Forge Pages is involved.
  '';

  ciScript = ''
    import json
    import os
    import subprocess
    import sys
    import tempfile
    import urllib.request
    from pathlib import Path


    class Error(Exception):
        pass


    def required(name):
        value = os.environ.get(name)
        if not value:
            raise Error(f"required repository CI setting {name} is empty or missing")
        return value


    def preview_number():
        try:
            number = int(required("SITE_PR_NUMBER"))
        except ValueError as error:
            raise Error("SITE_PR_NUMBER must be a positive integer") from error
        if number < 1:
            raise Error("SITE_PR_NUMBER must be a positive integer")
        return number


    def site_name(repository, number=None):
        project = repository.rsplit("/", 1)[-1].lower()
        return project if number is None else f"{project}-pr{number}"


    def write_configuration(directory):
        host = required("SITE_HOST")
        port_text = required("SITE_PORT")
        try:
            port = int(port_text)
        except ValueError as error:
            raise Error("SITE_PORT must be a TCP port number") from error
        if not 1 <= port <= 65535:
            raise Error("SITE_PORT must be a TCP port number")

        key = directory / "id_ed25519"
        key.write_text(required("SITE_DEPLOY_KEY") + "\n", encoding="utf-8")
        key.chmod(0o600)
        known_hosts = directory / "known-hosts"
        known_hosts.write_text(
            f"[{host}]:{port} {required('SITE_HOST_KEY')}\n", encoding="utf-8"
        )
        configuration = directory / "site.json"
        configuration.write_text(
            json.dumps(
                {
                    "host": host,
                    "key": str(key),
                    "knownHosts": str(known_hosts),
                    "port": port,
                }
            ),
            encoding="utf-8",
        )
        return configuration


    def run_site(root, configuration, arguments):
        subprocess.run(
            [
                sys.executable,
                str(root / "scripts/site.py"),
                "--config",
                str(configuration),
                *arguments,
            ],
            check=True,
        )


    def build_image(root, archive):
        subprocess.run(
            [
                "podman",
                "build",
                "--file",
                str(root / "Dockerfile"),
                "--tag",
                "localhost/project-site:ci",
                str(root),
            ],
            check=True,
        )
        subprocess.run(
            [
                "podman",
                "save",
                "--format",
                "docker-archive",
                "--output",
                str(archive),
                "localhost/project-site:ci",
            ],
            check=True,
        )


    def post_preview_address(repository, number):
        address = f"https://{site_name(repository, number)}.{required('SITE_DOMAIN')}"
        endpoint = (
            f"{required('SITE_API_URL').rstrip('/')}/repos/{repository}"
            f"/issues/{number}/comments"
        )
        request = urllib.request.Request(
            endpoint,
            data=json.dumps({"body": f"Preview: {address}"}).encode(),
            headers={
                "Authorization": f"Bearer {required('SITE_TOKEN')}",
                "Content-Type": "application/json",
            },
            method="POST",
        )
        with urllib.request.urlopen(request, timeout=30) as response:
            if not 200 <= response.status < 300:
                raise Error(f"posting the preview address returned HTTP {response.status}")


    def main():
        if len(sys.argv) != 2 or sys.argv[1] not in {"main", "preview", "remove"}:
            raise Error("usage: ci.py main|preview|remove")
        action = sys.argv[1]
        root = Path(__file__).resolve().parent.parent
        repository = required("SITE_REPOSITORY")
        forge = required("SITE_FORGE")
        if forge not in {"forgejo", "github"}:
            raise Error("SITE_FORGE must be forgejo or github")

        with tempfile.TemporaryDirectory(prefix="project-ci-") as temporary:
            directory = Path(temporary)
            configuration = write_configuration(directory)
            if action == "remove":
                run_site(
                    root,
                    configuration,
                    ["rm", site_name(repository, preview_number())],
                )
                return

            archive = directory / "image.tar"
            build_image(root, archive)
            deployment = [
                "push",
                "--image",
                str(archive),
                "--repository",
                repository,
                "--forge",
                forge,
            ]
            if action == "main":
                run_site(root, configuration, [*deployment, "--main"])
                return

            number = preview_number()
            run_site(
                root,
                configuration,
                [*deployment, "--preview", str(number)],
            )
            post_preview_address(repository, number)


    if __name__ == "__main__":
        try:
            main()
        except (Error, OSError, subprocess.CalledProcessError) as error:
            print(f"project CI: {error}", file=sys.stderr)
            sys.exit(1)
  '';

  documentationRules = ''
    # Documentation

    Keep each kind of knowledge where its reader looks for it. A value lives in the code, the reason for one line in a
    comment above it, and a fact about a machine on a facts page. A repeated manual procedure belongs in the README beside
    the work.

    The starter workflows' checks, deployment and repository CI settings are covered by [Project CI](ci.md).

    ## Decision records

    A decision record is only for a choice between real alternatives that shapes several files and that none of those files
    can show on its own. A setting, a fact or the reason for one line is not a decision record.

    Copy `decisions/template.md` for one decision per file in `decisions/`, and list every record under [Records](#records).
    Agents read these records before changing the repository's structure.

    A record quotes nobody and tells no history. It names no machine, person, address, number or product that could be
    swapped, so a rename cannot make it wrong. It states what holds in the present tense rather than describing today's
    configuration.

    Before a record is proposed, every line passes five checks:

    - It stands alone, or names the record it rests on as `(ADR-NNNN)` without repeating that record's words.
    - It holds for everything it covers. An exception is a comment in its own file, not an unexplained exception here.
    - It records a choice between alternatives, not a setting.
    - Each consequence follows from the choice and would not hold had a rejected option been taken.
    - It names no example of today: a kind of thing, never the one in use now, so swapping it needs no new record.

    A new or changed record goes to its owner before it lands. An accepted record is never edited. A changed decision gets a
    new record, and only the old record's status changes to `superseded by ADR-NNNN`.

    ## Records

    No decisions have been recorded yet.
  '';

  decisionTemplate = ''
    # ADR-NNNN: the decision in a few words

    status: accepted
    date: YYYY-MM-DD

    ## Context

    The situation that forces a choice. No machine, person, address or number: those change and this page doesn't.

    ## Decision

    What holds, in the present tense.

    ## Consequences

    What it gives and what it costs.

    ## Rejected options

    Each option with its real advantage, and the fact that rules it out.
  '';
in
{
  minimal = languageTemplate "[ ]";

  node = languageTemplate "[ nodejs ]";

  # The repository subtree is rooted at the name chosen at creation, keeping workspace and box paths out of the repo.
  project = {
    directories = [
      ".agents/skills"
      "tickets/done"
      "worktrees"
    ];
    files = {
      ".agents/mcp.json" = ''
        {
          "servers": {}
        }
      '';
      ".agents/workspace.md" = ''
        # Workspace

        ## Learnings
      '';
      ".envrc" = "use flake ./nix\nproject refresh\n";
      ".gitignore" = ".envrc\n";
      "nix/flake.nix" = simpleFlake "[ ]";
    };
    links = {
      ".claude/skills" = "../.agents/skills";
    };
    repository = {
      directories = [ ];
      files = {
        ".forgejo/workflows/ci.yml" = ''
          name: Project

          on:
            push:
              branches:
                - main
            pull_request:
              types:
                - opened
                - synchronize
                - reopened
                - labeled
                - unlabeled
                - closed

          jobs:
            check:
              runs-on: ''${{ vars.CI_RUNS_ON }}
              permissions:
                contents: read
              steps:
                # pinned: https://github.com/actions/checkout/releases
                - uses: actions/checkout@v7.0.1
                - run: bash scripts/check

            # Fork pull requests receive no deployment key, so their checks never become deployments.
            deploy:
              needs: check
              runs-on: ''${{ vars.CI_RUNS_ON }}
              if: >-
                vars.SITE_HOST &&
                (github.event_name == 'push' ||
                 github.event_name == 'pull_request' &&
                 github.event.pull_request.head.repo.full_name == github.repository &&
                 contains(github.event.pull_request.labels.*.name, 'preview') &&
                 github.event.action != 'unlabeled' &&
                 github.event.action != 'closed')
              permissions:
                contents: read
                issues: write
              env:
                SITE_API_URL: ''${{ github.api_url }}
                SITE_DEPLOY_KEY: ''${{ secrets.SITE_DEPLOY_KEY }}
                SITE_DOMAIN: ''${{ vars.SITE_DOMAIN }}
                SITE_FORGE: forgejo
                SITE_HOST: ''${{ vars.SITE_HOST }}
                SITE_HOST_KEY: ''${{ vars.SITE_HOST_KEY }}
                SITE_PORT: ''${{ vars.SITE_PORT }}
                SITE_PR_NUMBER: ''${{ github.event.pull_request.number || github.event.number }}
                SITE_REPOSITORY: ''${{ github.repository }}
                SITE_TOKEN: ''${{ secrets.GITHUB_TOKEN }}
              steps:
                # pinned: https://github.com/actions/checkout/releases
                - uses: actions/checkout@v7.0.1
                - if: github.event_name == 'push'
                  run: python3 scripts/ci.py main
                - if: github.event_name == 'pull_request'
                  run: python3 scripts/ci.py preview

            remove-preview:
              runs-on: ''${{ vars.CI_RUNS_ON }}
              if: >-
                github.event_name == 'pull_request' &&
                github.event.pull_request.head.repo.full_name == github.repository &&
                ((github.event.action == 'closed' && contains(github.event.pull_request.labels.*.name, 'preview')) ||
                 (github.event.action == 'unlabeled' && github.event.label.name == 'preview'))
              permissions:
                contents: read
              env:
                SITE_DEPLOY_KEY: ''${{ secrets.SITE_DEPLOY_KEY }}
                SITE_FORGE: forgejo
                SITE_HOST: ''${{ vars.SITE_HOST }}
                SITE_HOST_KEY: ''${{ vars.SITE_HOST_KEY }}
                SITE_PORT: ''${{ vars.SITE_PORT }}
                SITE_PR_NUMBER: ''${{ github.event.pull_request.number || github.event.number }}
                SITE_REPOSITORY: ''${{ github.repository }}
              steps:
                # pinned: https://github.com/actions/checkout/releases
                - uses: actions/checkout@v7.0.1
                - run: python3 scripts/ci.py remove
        '';
        ".github/workflows/ci.yml" = ''
          name: Project

          on:
            push:
              branches:
                - main
            pull_request:
              types:
                - opened
                - synchronize
                - reopened
                - labeled
                - unlabeled
                - closed

          jobs:
            check:
              runs-on: self-hosted
              container:
                image: ''${{ vars.CI_JOB_IMAGE }}
              permissions:
                contents: read
              steps:
                # pinned: https://github.com/actions/checkout/releases
                - uses: actions/checkout@v7.0.1
                - run: bash scripts/check

            # Fork pull requests receive no deployment key, so their checks never become deployments.
            deploy:
              needs: check
              runs-on: self-hosted
              container:
                image: ''${{ vars.CI_JOB_IMAGE }}
              if: >-
                vars.SITE_HOST &&
                (github.event_name == 'push' ||
                 github.event_name == 'pull_request' &&
                 github.event.pull_request.head.repo.full_name == github.repository &&
                 contains(github.event.pull_request.labels.*.name, 'preview') &&
                 github.event.action != 'unlabeled' &&
                 github.event.action != 'closed')
              permissions:
                contents: read
                issues: write
              env:
                SITE_API_URL: ''${{ github.api_url }}
                SITE_DEPLOY_KEY: ''${{ secrets.SITE_DEPLOY_KEY }}
                SITE_DOMAIN: ''${{ vars.SITE_DOMAIN }}
                SITE_FORGE: github
                SITE_HOST: ''${{ vars.SITE_HOST }}
                SITE_HOST_KEY: ''${{ vars.SITE_HOST_KEY }}
                SITE_PORT: ''${{ vars.SITE_PORT }}
                SITE_PR_NUMBER: ''${{ github.event.pull_request.number || github.event.number }}
                SITE_REPOSITORY: ''${{ github.repository }}
                SITE_TOKEN: ''${{ secrets.GITHUB_TOKEN }}
              steps:
                # pinned: https://github.com/actions/checkout/releases
                - uses: actions/checkout@v7.0.1
                - if: github.event_name == 'push'
                  run: python3 scripts/ci.py main
                - if: github.event_name == 'pull_request'
                  run: python3 scripts/ci.py preview

            remove-preview:
              runs-on: self-hosted
              container:
                image: ''${{ vars.CI_JOB_IMAGE }}
              if: >-
                github.event_name == 'pull_request' &&
                github.event.pull_request.head.repo.full_name == github.repository &&
                ((github.event.action == 'closed' && contains(github.event.pull_request.labels.*.name, 'preview')) ||
                 (github.event.action == 'unlabeled' && github.event.label.name == 'preview'))
              permissions:
                contents: read
              env:
                SITE_DEPLOY_KEY: ''${{ secrets.SITE_DEPLOY_KEY }}
                SITE_FORGE: github
                SITE_HOST: ''${{ vars.SITE_HOST }}
                SITE_HOST_KEY: ''${{ vars.SITE_HOST_KEY }}
                SITE_PORT: ''${{ vars.SITE_PORT }}
                SITE_PR_NUMBER: ''${{ github.event.pull_request.number || github.event.number }}
                SITE_REPOSITORY: ''${{ github.repository }}
              steps:
                # pinned: https://github.com/actions/checkout/releases
                - uses: actions/checkout@v7.0.1
                - run: python3 scripts/ci.py remove
        '';
        ".gitignore" = ".envrc\n";
        "AGENTS.md" = ''
          # Project

          Repository instructions, documentation and skills live here. Box and workflow configuration stays in the enclosing
          workspace.

          ## Learnings
        '';
        "docs/README.md" = documentationRules;
        "docs/ci.md" = ciDocumentation;
        "docs/decisions/template.md" = decisionTemplate;
        "scripts/check" = ''
          set -euo pipefail
          cd -- "$(dirname -- "$0")/.."

          empty_tree=$(git mktree </dev/null)
          git diff --check "$empty_tree" HEAD
        '';
        "scripts/ci.py" = ciScript;
        # A CI job cannot import the box-only client, so the generated repository carries the same source.
        "scripts/site.py" = builtins.readFile ./site.py;
      };
      links = { };
    };
  };

  python = languageTemplate "[ python3 uv ]";

  python-cuda = {
    directories = [ ];
    files = {
      ".envrc" = "use flake\n";
      ".gitignore" = ".envrc\n";
      "flake.nix" = ''
        {
          inputs.nixpkgs.url = "nixpkgs";

          outputs =
            { nixpkgs, ... }:
            let
              system = "x86_64-linux";
              pkgs = import nixpkgs {
                inherit system;
                config = {
                  allowUnfree = true;
                  cudaSupport = true;
                };
              };
              lib = pkgs.lib;
              cudaPackages = pkgs.cudaPackages;
              cudaHome = pkgs.symlinkJoin {
                name = "cuda-home";
                paths = [
                  (lib.getDev cudaPackages.cuda_cudart)
                  (lib.getLib cudaPackages.cuda_cudart)
                  cudaPackages.cuda_nvcc
                ];
              };
              runtimeLibs = [
                cudaPackages.cuda_cudart
                cudaPackages.cudnn
                cudaPackages.libcublas
                cudaPackages.nccl
                pkgs.stdenv.cc.cc.lib
                pkgs.zlib
              ];
            in
            {
              devShells.''${system}.default = pkgs.mkShell {
                packages = [
                  cudaHome
                  pkgs.python3
                  pkgs.python3Packages.torch-bin
                  pkgs.python3Packages.torchvision-bin
                  pkgs.uv
                ];

                # The matching host driver's libcuda must come first; a mismatched one can load and still expose no devices.
                shellHook = '''
                  export CUDA_HOME="''${cudaHome}"
                  export CUDAToolkit_ROOT="''${cudaHome}"
                  export NVCC_PREPEND_FLAGS="-I''${cudaHome}/include -L''${cudaHome}/lib''${NVCC_PREPEND_FLAGS:+ $NVCC_PREPEND_FLAGS}"
                  export LD_LIBRARY_PATH="/run/opengl-driver/lib:''${lib.makeLibraryPath runtimeLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
                ''';
              };
            };
        }
      '';
    };
    links = { };
  };

  rust = languageTemplate "[ cargo clippy rustc rustfmt ]";
}
