{
  config,
  fleet,
  lib,
  pkgs,
  secrets,
  ...
}:

let
  cfg = config.homelab.sitesLogin;
  agentSitesDomain = fleet.agentSites.domain;
  agentSitesWildcard = "*.${agentSitesDomain}";
  # Signing in shares no registrable domain, and therefore no cookies, with agent-controlled pages (see ADR-0016).
  loginName = "sites-login.${fleet.domain}";
  dexOrigin = "https://${loginName}";
  dexIssuer = "${dexOrigin}/dex";
  dexClientId = "site-proxy";
  oauth2ProxyAddress = "http://127.0.0.1:4180";
  checkerAddress = "127.0.0.1:4181";
  accessDirectory = "/var/lib/agent-sites/login";
  secretFile = name: secrets + "/${config.networking.hostName}/${name}.age";

  checkerProgram = pkgs.writeText "agent-sites-checker.py" ''
    import argparse
    import base64
    import re
    import http.client
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from pathlib import Path

    parser = argparse.ArgumentParser()
    parser.add_argument("--directory", required=True)
    parser.add_argument("--domain", required=True)
    parser.add_argument("--session", required=True)
    arguments = parser.parse_args()

    account_patterns = {
        "forgejo": re.compile(r"[0-9]+"),
        "github": re.compile(r"[0-9]+"),
        "kanidm": re.compile(
            r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
        ),
    }


    def varint(data, offset):
        value = 0
        for shift in range(0, 70, 7):
            if offset == len(data):
                raise ValueError("truncated subject")
            octet = data[offset]
            offset += 1
            value |= (octet & 127) << shift
            if octet < 128:
                return value, offset
        raise ValueError("invalid subject")


    # Dex's subject is its URL-safe base64 encoding of two length-delimited protobuf strings.
    def subject_account(subject):
        if not subject or len(subject) > 4096:
            raise ValueError("invalid subject")
        data = base64.b64decode(
            subject + "=" * (-len(subject) % 4), altchars=b"-_", validate=True
        )
        fields = {}
        offset = 0
        while offset < len(data):
            key, offset = varint(data, offset)
            number, wire = key >> 3, key & 7
            if number not in (1, 2) or wire != 2 or number in fields:
                raise ValueError("unexpected subject field")
            length, offset = varint(data, offset)
            end = offset + length
            if end > len(data):
                raise ValueError("truncated subject field")
            fields[number] = data[offset:end].decode("utf-8")
            offset = end
        if set(fields) != {1, 2}:
            raise ValueError("incomplete subject")
        number, connector = fields[1], fields[2]
        pattern = account_patterns.get(connector)
        if pattern is None or pattern.fullmatch(number) is None:
            raise ValueError("unknown connector identity")
        return connector, number


    def session(host, cookie):
        """Who the login proxy says this is: nginx asks for one check only, so this one asks for the other."""
        connection = http.client.HTTPConnection(arguments.session, timeout=10)
        try:
            connection.request("GET", "/oauth2/auth", headers={"Host": host, "Cookie": cookie, "X-Forwarded-Proto": "https"})
            answer = connection.getresponse()
            answer.read()
        finally:
            connection.close()
        return answer.status, answer.getheader("X-Auth-Request-User", ""), answer.getheader(
            "X-Auth-Request-Preferred-Username", ""
        )


    class Handler(BaseHTTPRequestHandler):
        def refuse(self, status):
            self.send_response(status)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def authorize(self):
            try:
                host = self.headers.get("X-Site-Host", "")
                suffix = "." + arguments.domain
                if not host.endswith(suffix):
                    raise ValueError("invalid site")
                site = host[: -len(suffix)]
                if re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", site) is None:
                    raise ValueError("invalid site")
                status, subject, name = session(host, self.headers.get("Cookie", ""))
                if status == 401:
                    self.refuse(401)
                    return
                if status != 202:
                    raise ValueError("no session answer")
                connector, number = subject_account(subject)
                account = connector + "-" + number
                expected = host + ":" + account + " 1;"
                entries = Path(
                    arguments.directory, "viewers", site + ".conf"
                ).read_text(encoding="utf-8").splitlines()
                if expected not in entries:
                    raise PermissionError("not a viewer")
            except (http.client.HTTPException, OSError, UnicodeError, ValueError):
                self.refuse(403)
                return

            if len(name) > 256 or any(ord(character) < 32 for character in name):
                name = ""
            try:
                name.encode("latin-1")
            except UnicodeEncodeError:
                name = ""

            self.send_response(202)
            self.send_header("X-Site-Account", account)
            self.send_header("X-Site-Account-Name", name)
            self.send_header("X-Site-Account-Number", number)
            self.end_headers()

        do_GET = authorize
        do_HEAD = authorize
        do_POST = authorize

        def log_message(self, format, *args):
            pass


    ThreadingHTTPServer(("127.0.0.1", 4181), Handler).serve_forever()
  '';

  checker = pkgs.writeShellScriptBin "agent-sites-checker" ''
    exec ${pkgs.python3}/bin/python3 ${checkerProgram} \
      --directory ${lib.escapeShellArg accessDirectory} \
      --domain ${lib.escapeShellArg agentSitesDomain} \
      --session ${lib.escapeShellArg (lib.removePrefix "http://" oauth2ProxyAddress)}
  '';

  provisionProgram = pkgs.writeText "site-login.py" ''
    import argparse
    import fcntl
    import json
    import os
    import re
    import subprocess
    import sys
    import urllib.error
    import urllib.parse
    import urllib.request
    from pathlib import Path

    parser = argparse.ArgumentParser()
    parser.add_argument("--dex-address", required=True)
    parser.add_argument("--dex-client-secret-file", required=True)
    parser.add_argument("--dex-proto", required=True)
    parser.add_argument("--domain", required=True)
    parser.add_argument("--forgejo-origin", required=True)
    parser.add_argument("--forgejo-token-file", required=True)
    parser.add_argument("--github-token-file", required=True)
    parser.add_argument("--grpcurl", required=True)
    parser.add_argument("--kanidm-origin", required=True)
    parser.add_argument("--kanidm-token-file", required=True)
    parser.add_argument("--lock-file", required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    create = commands.add_parser("create-person")
    create.add_argument("account")
    create.add_argument("display_name")
    register = commands.add_parser("register-site")
    register.add_argument("site")
    reset = commands.add_parser("reset-link")
    reset.add_argument("account")
    resolve = commands.add_parser("resolve")
    resolve.add_argument("connector", choices=("forgejo", "github", "kanidm"))
    resolve.add_argument("name")
    unregister = commands.add_parser("unregister-site")
    unregister.add_argument("site")
    arguments = parser.parse_args()

    os.umask(0o077)


    def secret(path):
        value = Path(path).read_text(encoding="utf-8").strip()
        if not value:
            raise ValueError("empty credential file")
        return value


    def json_request(method, url, headers, payload=None):
        data = None
        request_headers = {"Accept": "application/json", **headers}
        if payload is not None:
            data = json.dumps(payload).encode("utf-8")
            request_headers["Content-Type"] = "application/json"
        request = urllib.request.Request(
            url, data=data, headers=request_headers, method=method
        )
        with urllib.request.urlopen(request, timeout=20) as response:
            body = response.read()
        return json.loads(body) if body else {}


    def github_number(name):
        result = json_request(
            "GET",
            "https://api.github.com/users/" + urllib.parse.quote(name, safe=""),
            {
                "Authorization": "Bearer " + secret(arguments.github_token_file),
                "User-Agent": "site-login",
                # pinned: https://docs.github.com/en/rest/about-the-rest-api/api-versions
                "X-GitHub-Api-Version": "2026-03-10",
            },
        )
        number = result.get("id")
        if isinstance(number, bool) or not isinstance(number, int):
            raise ValueError("GitHub returned no numeric account ID")
        return str(number)


    def forgejo_number(name):
        result = json_request(
            "GET",
            arguments.forgejo_origin
            + "/api/v1/users/"
            + urllib.parse.quote(name, safe=""),
            {"Authorization": "token " + secret(arguments.forgejo_token_file)},
        )
        number = result.get("id")
        if isinstance(number, bool) or not isinstance(number, int):
            raise ValueError("Forgejo returned no numeric account ID")
        return str(number)


    def kanidm_request(method, path, payload=None):
        return json_request(
            method,
            arguments.kanidm_origin + path,
            {"Authorization": "Bearer " + secret(arguments.kanidm_token_file)},
            payload,
        )


    def attribute(entry, name):
        attributes = entry.get("attrs", entry)
        value = attributes.get(name)
        if isinstance(value, list):
            value = value[0] if value else None
        return value


    def kanidm_uuid(name):
        entry = kanidm_request(
            "GET", "/v1/person/" + urllib.parse.quote(name, safe="")
        )
        uuid = attribute(entry, "uuid")
        if not isinstance(uuid, str) or re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",
            uuid,
        ) is None:
            raise ValueError("Kanidm returned no account UUID")
        return uuid


    def create_person(account, display_name):
        if re.fullmatch(r"(?:github|forgejo)-[0-9]+", account):
            raise ValueError("forge accounts need no Kanidm person")
        if re.fullmatch(
            r"kanidm-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",
            account,
        ):
            return
        if re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,62}", account) is None:
            raise ValueError("invalid account name")
        if not display_name:
            display_name = account
        # Group membership is deliberately absent: this account can sign in only to a site that names it.
        kanidm_request(
            "POST",
            "/v1/person",
            {"attrs": {"displayname": [display_name], "name": [account]}},
        )


    def reset_link(account):
        prefix = "kanidm-"
        if account.startswith(prefix):
            account = account[len(prefix) :]
        if re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,62}", account) is None and re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",
            account,
        ) is None:
            raise ValueError("invalid Kanidm account")
        result = kanidm_request(
            "GET",
            "/v1/person/"
            + urllib.parse.quote(account, safe="")
            + "/_credential/_update_intent/86400",
        )
        token = result.get("token") if isinstance(result, dict) else None
        if not isinstance(token, str) or not token:
            raise ValueError("Kanidm returned no reset token")
        return (
            arguments.kanidm_origin
            + "/ui/reset?"
            + urllib.parse.urlencode({"token": token})
        )


    def dex_call(method, request):
        proto = Path(arguments.dex_proto)
        result = subprocess.run(
            [
                arguments.grpcurl,
                "-plaintext",
                "-import-path",
                str(proto.parent),
                "-proto",
                proto.name,
                "-d",
                "@",
                arguments.dex_address,
                "api.Dex/" + method,
            ],
            input=json.dumps(request),
            text=True,
            capture_output=True,
            check=False,
        )
        if result.returncode != 0:
            detail = result.stderr.strip()
            raise ValueError(
                "Dex " + method + " failed" + (": " + detail if detail else "")
            )
        return json.loads(result.stdout) if result.stdout.strip() else {}


    def change_site(site, remove):
        if re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+){0,31}", site) is None:
            raise ValueError("invalid site name")
        redirect = "https://" + site + "." + arguments.domain + "/oauth2/callback"
        with open(arguments.lock_file, "a", encoding="utf-8") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                client = dex_call("GetClient", {"id": "site-proxy"})["client"]
            except (KeyError, ValueError) as error:
                if remove or "not found" not in str(error).lower():
                    raise
                dex_call(
                    "CreateClient",
                    {
                        "client": {
                            "id": "site-proxy",
                            "name": "Site proxy",
                            "redirectUris": [redirect],
                            "secret": secret(arguments.dex_client_secret_file),
                        }
                    },
                )
                return

            redirects = client.get("redirectUris", client.get("redirect_uris", []))
            if not isinstance(redirects, list) or not all(
                isinstance(value, str) for value in redirects
            ):
                raise ValueError("Dex returned an invalid redirect list")
            updated = set(redirects)
            if remove:
                updated.discard(redirect)
            else:
                updated.add(redirect)
            # UpdateClient replaces this list but leaves the client secret and other fields untouched.
            response = dex_call(
                "UpdateClient",
                {"id": "site-proxy", "redirect_uris": sorted(updated)},
            )
            if response.get("not_found", response.get("notFound", False)):
                raise ValueError("Dex client disappeared during update")


    try:
        if arguments.command == "create-person":
            create_person(arguments.account, arguments.display_name)
        elif arguments.command == "register-site":
            change_site(arguments.site, False)
        elif arguments.command == "reset-link":
            print(reset_link(arguments.account))
        elif arguments.command == "resolve":
            if arguments.connector == "github":
                number = github_number(arguments.name)
            elif arguments.connector == "forgejo":
                number = forgejo_number(arguments.name)
            else:
                number = kanidm_uuid(arguments.name)
            print(arguments.connector + "-" + number)
        elif arguments.command == "unregister-site":
            change_site(arguments.site, True)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print("site-login: " + str(error), file=sys.stderr)
        sys.exit(1)
  '';

  siteLogin = pkgs.writeShellScriptBin "site-login" ''
    exec ${pkgs.python3}/bin/python3 ${provisionProgram} \
      --dex-address 127.0.0.1:5557 \
      --dex-client-secret-file ${config.age.secrets.site-dex-client.path} \
      --dex-proto ${pkgs.dex-oidc.src}/api/v2/api.proto \
      --domain ${lib.escapeShellArg agentSitesDomain} \
      --forgejo-origin ${lib.escapeShellArg "https://git.${fleet.domain}"} \
      --forgejo-token-file ${config.age.secrets.site-forgejo-token.path} \
      --github-token-file ${config.age.secrets.site-github-token.path} \
      --grpcurl ${pkgs.grpcurl}/bin/grpcurl \
      --kanidm-origin ${lib.escapeShellArg "https://login.${fleet.domain}"} \
      --kanidm-token-file ${config.age.secrets.kanidm-devbox-sites-login-provisioner.path} \
      --lock-file ${accessDirectory}/provision.lock \
      "$@"
  '';

  dexEnvironment = pkgs.writeShellApplication {
    name = "sites-login-dex-environment";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      umask 077
      {
        printf 'FORGEJO_CLIENT_SECRET=%s\n' "$(cat ${config.age.secrets.site-forgejo-client-secret.path})"
        printf 'GITHUB_CLIENT_SECRET=%s\n' "$(cat ${config.age.secrets.site-github-client-secret.path})"
        printf 'KANIDM_CLIENT_SECRET=%s\n' "$(cat ${config.age.secrets.site-kanidm-client-secret.path})"
      } > /run/dex-login/environment
    '';
  };
in
{
  imports = [ ../nginx-edge ];

  options.homelab.sitesLogin = {
    accessDirectory = lib.mkOption {
      default = accessDirectory;
      description = ''
        Directory for the sites service's authorization maps. public/*.conf contains `<host> 1;` lines for public
        sites. viewers/*.conf contains `<host>:<account> 1;` lines, where account is the stable connector-qualified
        identity `github-<number>`, `forgejo-<number>` or `kanidm-<uuid>`, never a mutable login name. The writer
        installs completed files atomically as root with nginx group read access and mode 0640, then reloads nginx.
        It must remove stale entries when a site's owner, viewers or public state changes.
      '';
      readOnly = true;
      type = lib.types.str;
    };
    forgejo.clientId = lib.mkOption {
      description = "The OAuth2 client ID issued by the fleet's Forgejo for Dex's OIDC connector.";
      type = lib.types.str;
    };
    github.clientId = lib.mkOption {
      description = "The client ID of the GitHub OAuth application used only by Dex.";
      type = lib.types.str;
    };
    provisionCommand = lib.mkOption {
      default = "${siteLogin}/bin/site-login";
      description = ''
        The restricted provisioning command. It resolves a named connector account to its stable number, creates a
        Kanidm person in no service group, emits a one-day public credential-reset link, and adds or removes one
        site's callback on the single Dex client. It accepts no arbitrary identity-provider operation.
      '';
      readOnly = true;
      type = lib.types.str;
    };
  };

  config = {
    age.secrets = {
      # Kanidm declares the client on its own host; Dex needs a separate reader for the same shared file here.
      site-kanidm-client-secret = {
        file = secrets + "/shared/kanidm-devbox-sites-login.age";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      kanidm-devbox-sites-login-provisioner = {
        file = secrets + "/shared/kanidm-devbox-sites-login-provisioner.age";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      site-cookie-key = {
        file = secretFile "site-cookie-key";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      site-dex-client = {
        file = secretFile "site-dex-client";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      site-forgejo-client-secret = {
        file = secretFile "site-forgejo-client-secret";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      site-forgejo-token = {
        file = secretFile "site-forgejo-token";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      site-github-client-secret = {
        file = secretFile "site-github-client-secret";
        group = "root";
        mode = "0400";
        owner = "root";
      };
      site-github-token = {
        file = secretFile "site-github-token";
        group = "root";
        mode = "0400";
        owner = "root";
      };
    };

    assertions = [
      {
        assertion = config.networking.hostName == fleet.agentSites.host;
        message = "devbox-sites-login must run on the fleet's agent-sites host.";
      }
    ];

    environment.systemPackages = [ siteLogin ];

    homelab.agentSites = {
      identityVariable = "$agent_site_account";
      reservedNames = [ "sites-login" ];
    };

    services = {
      dex = {
        enable = true;
        environmentFile = "/run/dex-login/environment";
        settings = {
          connectors = [
            {
              config = {
                clientID = cfg.forgejo.clientId;
                clientSecret = "$FORGEJO_CLIENT_SECRET";
                # Site identities need no mailbox, and a missing mail claim must not exclude an account.
                insecureSkipEmailVerified = true;
                issuer = "https://git.${fleet.domain}";
                pkceChallenge = "S256";
                redirectURI = "${dexIssuer}/callback";
                scopes = [ "profile" ];
              };
              id = "forgejo";
              name = "Forgejo";
              type = "oidc";
            }
            {
              config = {
                clientID = cfg.github.clientId;
                clientSecret = "$GITHUB_CLIENT_SECRET";
                redirectURI = "${dexIssuer}/callback";
              };
              id = "github";
              name = "GitHub";
              type = "github";
            }
            {
              config = {
                clientID = "devbox-sites-login";
                clientSecret = "$KANIDM_CLIENT_SECRET";
                # People named only on a site belong to no Kanidm client group and may have no mail address.
                insecureSkipEmailVerified = true;
                issuer = "https://login.${fleet.domain}/oauth2/openid/devbox-sites-login";
                pkceChallenge = "S256";
                redirectURI = "${dexIssuer}/callback";
                scopes = [ "profile" ];
              };
              id = "kanidm";
              name = "Kanidm";
              type = "oidc";
            }
          ];
          # Only loopback provisioning can reach the administrative API; other machines have no route to it.
          grpc.addr = "127.0.0.1:5557";
          issuer = dexIssuer;
          storage = {
            config.file = "/var/lib/dex/dex.db";
            type = "sqlite3";
          };
          web.http = "127.0.0.1:5556";
        };
      };

      nginx = {
        commonHttpConfig = lib.mkAfter ''
          map $host $agent_site_public {
            default 0;
            include ${accessDirectory}/public/*.conf;
          }
          # A site gets its own cookies but never the login's, which can come in several parts.
          map $http_cookie $agent_site_cookie_1 {
            default $http_cookie;
            "~^(?<before_1>.*?)_oauth2_proxy[^=;]*=[^;]*(?:; *)?(?<after_1>.*)$" $before_1$after_1;
          }
          map $agent_site_cookie_1 $agent_site_cookie_2 {
            default $agent_site_cookie_1;
            "~^(?<before_2>.*?)_oauth2_proxy[^=;]*=[^;]*(?:; *)?(?<after_2>.*)$" $before_2$after_2;
          }
          map $agent_site_cookie_2 $agent_site_cookie_3 {
            default $agent_site_cookie_2;
            "~^(?<before_3>.*?)_oauth2_proxy[^=;]*=[^;]*(?:; *)?(?<after_3>.*)$" $before_3$after_3;
          }
          map $agent_site_cookie_3 $agent_site_cookie {
            default $agent_site_cookie_3;
            ~_oauth2_proxy "";
          }
        '';
        virtualHosts = {
          ${agentSitesWildcard}.locations = {
            "/" = {
              extraConfig = lib.mkAfter ''
                auth_request /agent-sites/authorize;
                auth_request_set $agent_site_account $upstream_http_x_site_account;
                auth_request_set $agent_site_account_name $upstream_http_x_site_account_name;
                auth_request_set $agent_site_account_number $upstream_http_x_site_account_number;
                error_page 401 = @agent-sites-login;

                # Login cookies authenticate viewers to the proxy and must never become application input.
                proxy_set_header Cookie $agent_site_cookie;
                proxy_set_header X-Site-Account $agent_site_account;
                proxy_set_header X-Site-Account-Name $agent_site_account_name;
                proxy_set_header X-Site-Account-Number $agent_site_account_number;
              '';
            };
            "= /agent-sites/authorize" = {
              extraConfig = ''
                internal;
                if ($agent_site_public = 1) {
                  return 202;
                }
                proxy_pass_request_body off;
                proxy_set_header Content-Length "";
                proxy_set_header X-Site-Host $host;
              '';
              proxyPass = "http://${checkerAddress}/";
              recommendedProxySettings = false;
            };
            "@agent-sites-login" = {
              extraConfig = ''
                # The way back goes in a header, where an address with several parameters stays whole.
                rewrite ^ /oauth2/start? break;
                proxy_method GET;
                proxy_pass_request_body off;
                proxy_set_header Content-Length "";
                proxy_set_header Host $host;
                proxy_set_header X-Forwarded-Proto $scheme;
                proxy_set_header X-Forwarded-Host $host;
                proxy_set_header X-Auth-Request-Redirect $scheme://$host$request_uri;
              '';
              proxyPass = oauth2ProxyAddress;
              recommendedProxySettings = false;
            };
            "^~ /oauth2/" = {
              extraConfig = ''
                auth_request off;
                proxy_set_header Host $host;
                proxy_set_header X-Real-IP $remote_addr;
                proxy_set_header X-Forwarded-For $remote_addr;
                proxy_set_header X-Forwarded-Proto $scheme;
                proxy_set_header X-Forwarded-Host $host;
                proxy_set_header X-Forwarded-Uri $request_uri;
                proxy_set_header X-Original-URI $request_uri;
                proxy_set_header X-Scheme $scheme;
                proxy_set_header X-Auth-Request-Redirect $scheme://$host$request_uri;
              '';
              proxyPass = oauth2ProxyAddress;
              recommendedProxySettings = false;
            };
          };
          ${loginName} = {
            enableACME = true;
            forceSSL = true;
            locations."/" = {
              extraConfig = ''
                proxy_set_header Host $host;
                proxy_set_header X-Real-IP $remote_addr;
                proxy_set_header X-Forwarded-For $remote_addr;
                proxy_set_header X-Forwarded-Proto $scheme;
                proxy_set_header X-Forwarded-Host $host;
                proxy_set_header X-Forwarded-Server $hostname;
                proxy_set_header Forwarded "";
              '';
              proxyPass = "http://127.0.0.1:5556";
              recommendedProxySettings = false;
            };
          };
        };
      };

      oauth2-proxy = {
        enable = true;
        clientID = dexClientId;
        clientSecretFile = config.age.secrets.site-dex-client.path;
        cookie = {
          # Omitting a cookie domain makes every site's session and state cookies host-only.
          domain = null;
          httpOnly = true;
          secretFile = config.age.secrets.site-cookie-key.path;
          secure = true;
        };
        extraConfig = {
          code-challenge-method = "S256";
          # The account pool has no mailbox requirement; the subject is the durable session identity.
          email-domain = "*";
          oidc-email-claim = "sub";
          whitelist-domain = ".${agentSitesDomain}";
        };
        httpAddress = oauth2ProxyAddress;
        oidcIssuerUrl = dexIssuer;
        provider = "oidc";
        reverseProxy = true;
        scope = "openid profile";
        setXauthrequest = true;
        trustedProxyIP = [ "127.0.0.1" ];
        upstream = [ "static://202" ];
      };
    };

    systemd = {
      services = {
        dex = {
          # Dex looks its connectors up as it starts and stays up without the ones it can't resolve.
          after = [
            "dex-login-environment.service"
            "network-online.target"
          ];
          requires = [ "dex-login-environment.service" ];
          serviceConfig = {
            # Dex exits 2 when it is told to stop, which would alert at every switch that restarts it. A crash exits 2 as
            # well, so it is started again whatever the status; one that keeps crashing still fails, and alerts.
            Restart = "always";
            RestartSec = 5;
            StateDirectory = "dex";
            SuccessExitStatus = 2;
          };
          wants = [ "network-online.target" ];
        };
        dex-login-environment = {
          description = "Assemble Dex connector credentials without placing them in the Nix store";
          serviceConfig = {
            ExecStart = "${dexEnvironment}/bin/sites-login-dex-environment";
            RemainAfterExit = true;
            RuntimeDirectory = "dex-login";
            RuntimeDirectoryMode = "0700";
            Type = "oneshot";
          };
        };
        oauth2-proxy = {
          # Existing signed cookies remain usable when Dex or one of its connectors is unavailable.
          after = [
            "dex.service"
            "nginx.service"
          ];
          # It asks Dex for its settings by the public name, which can take a while to answer after a boot.
          serviceConfig.RestartSec = "5s";
          startLimitIntervalSec = 0;
          wants = [ "dex.service" ];
        };
        site-login-checker = {
          description = "Authorize a Dex subject against one site's stable account list";
          serviceConfig = {
            DynamicUser = true;
            ExecStart = "${checker}/bin/agent-sites-checker";
            LockPersonality = true;
            MemoryDenyWriteExecute = true;
            NoNewPrivileges = true;
            PrivateDevices = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            Restart = "on-failure";
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
            ];
            RestrictNamespaces = true;
            RestrictSUIDSGID = true;
            SupplementaryGroups = [ config.services.nginx.group ];
            SystemCallArchitectures = "native";
            SystemCallFilter = [
              "@system-service"
              "~@privileged @setuid @keyring"
            ];
            Type = "simple";
          };
          wantedBy = [ "multi-user.target" ];
        };
      };
      tmpfiles.rules = [
        "d ${accessDirectory} 0750 root ${config.services.nginx.group} -"
        "d ${accessDirectory}/public 0750 root ${config.services.nginx.group} -"
        "d ${accessDirectory}/viewers 0750 root ${config.services.nginx.group} -"
      ];
    };
  };
}
