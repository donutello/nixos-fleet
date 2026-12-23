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
              provider, repository, pull_request = args
              pull_path = repository_path(repository) + f"/pulls/{pull_request}"
              pull = api(provider, "GET", pull_path)
              base = pull.get("base")
              # The approved action is specifically a merge into main.
              if not isinstance(base, dict) or base.get("ref") != "main":
                  raise Failure("the pull request does not target main")
              if provider == "github":
                  api(
                      provider,
                      "PUT",
                      pull_path + "/merge",
                      {"merge_method": "merge"},
                  )
              else:
                  api(provider, "POST", pull_path + "/merge", {"Do": "merge"})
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
      "Merge a pull request into main on GitHub or the forge"
      [
        providerArgument
        repositoryArgument
        pullRequestArgument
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

  giteaTools = [
    "branch_read"
    "branch_write"
    "issue_read"
    "issue_write"
    "list_issues"
    "list_pull_requests"
    "pull_request_read"
    "pull_request_review_write"
    "pull_request_write"
    "release_read"
    "release_write"
    "repo_read"
    "repo_write"
    "search_issues"
    "search_repos"
    "tag_read"
    "tag_write"
  ];

  githubMcp = pkgs.writeShellApplication {
    name = "github-mcp-stdio";
    runtimeInputs = [ pkgs.github-mcp-server ];
    text = ''
      tokenFile="$HOME/.config/forge-tools/github-token"
      if [ -z "''${GITHUB_PERSONAL_ACCESS_TOKEN:-}" ]; then
        if [ ! -f "$tokenFile" ]; then
          printf 'Set GITHUB_PERSONAL_ACCESS_TOKEN or create %s\n' "$tokenFile" >&2
          exit 1
        fi
        GITHUB_PERSONAL_ACCESS_TOKEN="$(< "$tokenFile")"
        export GITHUB_PERSONAL_ACCESS_TOKEN
      fi
      exec github-mcp-server stdio --toolsets context,repos,issues,pull_requests,actions
    '';
  };

  forgejoMcp = pkgs.writeShellApplication {
    name = "forgejo-mcp-stdio";
    runtimeInputs = [ pkgs.gitea-mcp-server ];
    text = ''
      tokenFile="$HOME/.config/forge-tools/forgejo-token"
      if [ -z "''${GITEA_ACCESS_TOKEN:-}" ] && [ -z "''${GITEA_ACCESS_TOKEN_FILE:-}" ]; then
        if [ ! -f "$tokenFile" ]; then
          printf 'Set GITEA_ACCESS_TOKEN or create %s\n' "$tokenFile" >&2
          exit 1
        fi
        GITEA_ACCESS_TOKEN_FILE="$tokenFile"
        export GITEA_ACCESS_TOKEN_FILE
      fi
      # An explicit host keeps the token away from the client's public default host.
      exec gitea-mcp -t stdio --host ${forgeUrl} --tools ${lib.concatStringsSep "," giteaTools}
    '';
  };

  boxModule =
    { modules, pkgs, ... }:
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

      homelab.mcp = {
        use-forgejo = {
          command = [ (lib.getExe forgejoMcp) ];
          enabledByDefault = false;
        };
        use-github = {
          command = [ (lib.getExe githubMcp) ];
          enabledByDefault = false;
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

    homelab = {
      approval.commands = lib.listToAttrs (lib.concatMap personCommands people);
      devbox.containerModules = [ boxModule ];
    };
  };
}
