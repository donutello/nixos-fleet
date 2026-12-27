{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  people = lib.attrNames fleet.people;
  # OWNER/NAME of the repositories whose default branch agents don't push to. The machines' own is always one of them.
  protected =
    lib.optional (fleet ? configRepository) (
      lib.concatStringsSep "/" (
        lib.takeEnd 2 (lib.splitString "/" (lib.removeSuffix ".git" fleet.configRepository.url))
      )
    )
    ++ fleet.protectedRepositories or [ ];
  forgeUrl = "https://git.${fleet.domain}";

  # Request APIs accept a token for one call; using the CLIs here would create durable root logins on the server.
  approvalTool =
    person:
    pkgs.writeScriptBin "forge-approval-${person}" ''
      #!${pkgs.python3}/bin/python3
      import json
      import sys
      import urllib.error
      import urllib.parse
      import urllib.request
      from pathlib import Path

      BASE_URLS = {
          "forgejo": "${forgeUrl}/api/v1",
          "github": "https://api.github.com",
      }
      TOKEN_FILES = {
          "forgejo": Path("${config.age.secrets."forge-approval-${person}".path}"),
          "github": Path("${config.age.secrets."github-approval-${person}".path}"),
      }


      class Failure(Exception):
          pass


      class NoRedirect(urllib.request.HTTPRedirectHandler):
          def redirect_request(self, req, fp, code, msg, headers, newurl):
              return None


      # Neither a redirect nor an ambient proxy may carry an approval token elsewhere.
      OPENER = urllib.request.build_opener(
          urllib.request.ProxyHandler({}), NoRedirect()
      )


      def api(provider, method, path, payload=None):
          token = TOKEN_FILES[provider].read_text(encoding="utf-8").strip()
          if not token:
              raise Failure(f"the {provider} approval token is empty")

          authorization = (
              f"Bearer {token}" if provider == "github" else f"token {token}"
          )
          headers = {
              "Accept": (
                  "application/vnd.github+json"
                  if provider == "github"
                  else "application/json"
              ),
              "Authorization": authorization,
              "User-Agent": "fleet-forge-approval",
          }
          data = None
          if payload is not None:
              data = json.dumps(payload).encode("utf-8")
              headers["Content-Type"] = "application/json"

          request = urllib.request.Request(
              BASE_URLS[provider] + path,
              data=data,
              headers=headers,
              method=method,
          )
          try:
              with OPENER.open(request, timeout=30) as response:
                  body = response.read()
          except urllib.error.HTTPError as error:
              detail = error.read(2048).decode("utf-8", errors="replace")
              raise Failure(
                  f"{provider} returned HTTP {error.code}: {detail}"
              ) from error
          except (OSError, urllib.error.URLError) as error:
              raise Failure(f"{provider} request failed: {error}") from error

          return json.loads(body) if body else {}


      def repository_path(repository):
          owner, name = repository.split("/", 1)
          quoted_owner = urllib.parse.quote(owner, safe="")
          quoted_name = urllib.parse.quote(name, safe="")
          return f"/repos/{quoted_owner}/{quoted_name}"


      def main():
          if len(sys.argv) < 2:
              raise Failure("missing action")
          action = sys.argv[1]
          args = sys.argv[2:]

          if action == "branch-delete":
              provider, repository, branch = args
              quoted_branch = urllib.parse.quote(branch, safe="")
              if provider == "github":
                  path = (
                      repository_path(repository)
                      + f"/git/refs/heads/{quoted_branch}"
                  )
              else:
                  path = repository_path(repository) + f"/branches/{quoted_branch}"
              api(provider, "DELETE", path)
          elif action == "collaborator-add":
              provider, repository, collaborator, permission = args
              quoted_collaborator = urllib.parse.quote(collaborator, safe="")
              api(
                  provider,
                  "PUT",
                  repository_path(repository)
                  + f"/collaborators/{quoted_collaborator}",
                  {"permission": permission},
              )
          elif action == "collaborator-remove":
              provider, repository, collaborator = args
              quoted_collaborator = urllib.parse.quote(collaborator, safe="")
              api(
                  provider,
                  "DELETE",
                  repository_path(repository)
                  + f"/collaborators/{quoted_collaborator}",
              )
          elif action == "main-merge":
              provider, repository, pull_request, commit, link, title = args
              pull_path = repository_path(repository) + f"/pulls/{pull_request}"
              pull = api(provider, "GET", pull_path)
              # The person decided by what they were shown, so nothing else is merged.
              if pull["title"] != title or pull["html_url"] != link:
                  raise Failure("the pull request isn't the one that was shown")
              if pull["head"]["sha"] != commit:
                  raise Failure("the pull request has changed since it was shown")
              if pull["base"]["ref"] != pull["base"]["repo"]["default_branch"]:
                  raise Failure("the pull request doesn't go into the default branch")
              if provider == "github":
                  api(
                      provider,
                      "PUT",
                      pull_path + "/merge",
                      {"merge_method": "merge", "sha": commit},
                  )
              else:
                  api(
                      provider,
                      "POST",
                      pull_path + "/merge",
                      {"Do": "merge", "head_commit_id": commit},
                  )
          elif action == "release-delete":
              provider, repository, release_id = args
              api(
                  provider,
                  "DELETE",
                  repository_path(repository) + f"/releases/{release_id}",
              )
          elif action == "release-publish":
              provider, repository, release_id = args
              api(
                  provider,
                  "PATCH",
                  repository_path(repository) + f"/releases/{release_id}",
                  {"draft": False},
              )
          elif action == "repository-delete":
              provider, repository = args
              api(provider, "DELETE", repository_path(repository))
          elif action == "repository-settings":
              provider, repository, raw_settings = args
              settings = json.loads(raw_settings)
              if not isinstance(settings, dict):
                  raise Failure("repository settings must be a JSON object")
              api(provider, "PATCH", repository_path(repository), settings)
          elif action == "issue-open":
              repository, title, body = args
              api(
                  "github",
                  "POST",
                  repository_path(repository) + "/issues",
                  {"body": body, "title": title},
              )
          elif action == "main-protect":
              (repository,) = args
              api(
                  "github",
                  "PUT",
                  repository_path(repository) + "/branches/main/protection",
                  {
                      "allow_deletions": False,
                      "allow_force_pushes": False,
                      "enforce_admins": True,
                      "required_pull_request_reviews": {
                          "required_approving_review_count": 0
                      },
                      "required_status_checks": None,
                      "restrictions": None,
                  },
              )
          else:
              raise Failure(f"unknown action: {action}")

          print(f"{action} completed")


      if __name__ == "__main__":
          try:
              main()
          except (Failure, OSError, ValueError) as error:
              print(str(error), file=sys.stderr)
              sys.exit(1)
    '';

  argument = name: pattern: { inherit name pattern; };
  providerArgument = argument "provider" "(github|forgejo)";
  repositoryArgument = argument "repository" "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+";
  branchArgument = argument "branch" "[A-Za-z0-9._/-]+";
  collaboratorArgument = argument "collaborator" "[A-Za-z0-9_.-]+";
  permissionArgument = argument "permission" "[a-z]+";
  pullRequestArgument = argument "pullRequest" "[1-9][0-9]*";
  releaseIdArgument = argument "releaseId" "[1-9][0-9]*";
  settingsArgument = argument "settings" "(?s:.+)";
  titleArgument = argument "title" ".+";
  # The approver decides by what they see, so characters that hide or reorder text are refused.
  shownTitleArgument = argument "title" ''[^\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]+'';
  bodyArgument = argument "body" "(?s:.+)";

  approvalCommand = person: verb: action: description: arguments: {
    name = "${config.networking.hostName}/${verb}-${person}";
    value = {
      inherit arguments;
      argv = [
        (lib.getExe (approvalTool person))
        action
      ]
      ++ map (item: "{${item.name}}") arguments;
      channel = person;
      inherit description;
    };
  };

  personCommands = person: [
    (approvalCommand person "forge-branch-delete" "branch-delete"
      "Delete a branch on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        branchArgument
      ]
    )
    (approvalCommand person "forge-collaborator-add" "collaborator-add"
      "Add or change a repository collaborator on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        collaboratorArgument
        permissionArgument
      ]
    )
    (approvalCommand person "forge-collaborator-remove" "collaborator-remove"
      "Remove a repository collaborator on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        collaboratorArgument
      ]
    )
    (approvalCommand person "forge-main-merge" "main-merge"
      "MERGE a pull request into the default branch on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        pullRequestArgument
        (argument "commit" "[0-9a-f]{40,64}")
        (argument "link" "https://[A-Za-z0-9._/-]+")
        shownTitleArgument
      ]
    )
    (approvalCommand person "forge-release-delete" "release-delete"
      "Delete a release by its numeric ID on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        releaseIdArgument
      ]
    )
    (approvalCommand person "forge-release-publish" "release-publish"
      "Publish a draft release by its numeric ID on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        releaseIdArgument
      ]
    )
    (approvalCommand person "forge-repository-delete" "repository-delete"
      "Delete a repository on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
      ]
    )
    (approvalCommand person "forge-repository-settings" "repository-settings"
      "Change repository settings with a JSON object on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        settingsArgument
      ]
    )
    (approvalCommand person "github-issue-open" "issue-open"
      "Open an issue in another owner's GitHub repository"
      [
        repositoryArgument
        titleArgument
        bodyArgument
      ]
    )
    (approvalCommand person "github-main-protect" "main-protect"
      "Protect main on a GitHub repository, including administrators"
      [ repositoryArgument ]
    )
  ];

  # Each box gets only its person's socket; the tokens stay here.
  proposalSockets = "/run/propose-changes";
  proposalSettings = pkgs.writeText "propose-changes.json" (
    builtins.toJSON {
      forgejo = {
        api = "${forgeUrl}/api/v1";
        git = forgeUrl;
        inherit protected;
      };
      github = {
        api = "https://api.github.com";
        git = "https://github.com";
        inherit protected;
      };
    }
  );

  boxModule =
    {
      devbox,
      modules,
      pkgs,
      ...
    }:
    {
      imports = [ modules.mcp-servers ];

      environment = {
        # These settings apply even when an agent invokes the CLI outside an interactive shell.
        sessionVariables = {
          APPROVAL_HOST = config.networking.hostName;
          GH_NO_EXTENSION_UPDATE_NOTIFIER = "1";
          GH_NO_UPDATE_NOTIFIER = "1";
          GH_TELEMETRY = "false";
        };
        systemPackages = [
          pkgs.gh
          pkgs.tea
        ];
      };

      homelab.mcp.propose-changes = {
        command = [
          "${pkgs.python3.withPackages (ps: [ ps.mcp ])}/bin/python3"
          "${./server.py}"
        ];
        enabledByDefault = true;
        environment = {
          APPROVAL_HOST = config.networking.hostName;
          PATH = "${lib.makeBinPath [ pkgs.gitMinimal ]}:/run/current-system/sw/bin";
          PROPOSE_PERSON = devbox.user;
          PROPOSE_SOCKET = "${proposalSockets}/socket";
        };
      };
    };
in
{
  imports = [
    ../matrix-approval
    ../devbox
  ];

  config = {
    age.secrets = lib.listToAttrs (
      lib.concatMap (
        person:
        map
          (
            kind:
            let
              name = "${kind}-approval-${person}";
            in
            {
              inherit name;
              value = {
                file = secrets + "/${config.networking.hostName}/${name}.age";
                group = "root";
                mode = "0400";
                owner = "root";
              };
            }
          )
          [
            "forge"
            "github"
          ]
      ) people
    );

    containers = lib.mapAttrs' (
      person: box:
      lib.nameValuePair box.containerName {
        bindMounts.${proposalSockets} = {
          hostPath = "${proposalSockets}/${person}";
          isReadOnly = false;
        };
      }
    ) config.homelab.devbox.boxes;

    homelab = {
      approval.commands = lib.listToAttrs (lib.concatMap personCommands people);
      devbox.containerModules = [ boxModule ];
    };

    systemd = {
      services = lib.mapAttrs' (
        person: _:
        lib.nameValuePair "propose-changes-${person}@" {
          description = "Read repositories and propose changes for ${person}'s agents";
          path = [
            pkgs.bash
            pkgs.gitMinimal
          ];
          serviceConfig = {
            CapabilityBoundingSet = "";
            DynamicUser = true;
            ExecStart = "${lib.getExe pkgs.python3} ${./propose.py} ${proposalSettings}";
            LoadCredential = [
              "forgejo:${config.age.secrets."forge-approval-${person}".path}"
              "github:${config.age.secrets."github-approval-${person}".path}"
            ];
            MemoryMax = "2G";
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            RuntimeMaxSec = 300;
            StandardError = "journal";
            StandardInput = "socket";
            StandardOutput = "socket";
          };
        }
      ) config.homelab.devbox.boxes;
      sockets = lib.mapAttrs' (
        person: _:
        lib.nameValuePair "propose-changes-${person}" {
          description = "Where ${person}'s agents propose changes";
          socketConfig = {
            Accept = true;
            ListenStream = "${proposalSockets}/${person}/socket";
            MaxConnections = 8;
            SocketMode = "0600";
            SocketUser = person;
          };
          wantedBy = [ "sockets.target" ];
        }
      ) config.homelab.devbox.boxes;
      # A box binds its folder at its start, which can come before the socket's.
      tmpfiles.rules = lib.mapAttrsToList (
        person: _: "d ${proposalSockets}/${person} 0755 root root - -"
      ) config.homelab.devbox.boxes;
    };
  };
}
