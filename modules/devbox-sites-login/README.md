# Agents' sites login

Dex at `sites-login.<fleet.domain>` offers GitHub, the fleet's Forgejo and Kanidm. It has one OAuth2 client, the
site proxy. The sign-in page is on the services' domain rather than the agents' domain, so no agent-controlled page
shares its registrable domain or cookies. Its virtual host has an ordinary certificate for its own name, checked
over HTTP; it does not use the agents' wildcard certificate.

GitHub and Forgejo visitors exist only for that sign-in: no account or group is created for them elsewhere.
oauth2-proxy holds each site's session in a host-only cookie on the site's own name. For a non-public site, nginx
validates that cookie and then asks the local checker whether the Dex subject is on the site's viewer list. The
checker compares the connector and immutable account number, never a login name. nginx removes the cookie before
proxying and gives the site the visitor's account number and preferred name in `X-Site-Account-Number` and
`X-Site-Account-Name`. Public sites skip both checks.

## Initial setup

Set `homelab.sitesLogin.github.clientId` and `homelab.sitesLogin.forgejo.clientId` in the importing host's fleet
configuration. Create both OAuth applications with this callback, replacing the domain expression with its value:

```text
https://sites-login.<services-domain>/dex/callback
```

The Forgejo application must issue OpenID Connect tokens with the `openid` and `profile` scopes and support PKCE
S256. Its issuer is the forge's public origin without a trailing slash. Site callbacks remain
`https://<site>.<agent-sites-domain>/oauth2/callback`; do not register those callbacks on the GitHub or Forgejo
applications.

Create the following agenix files through the fleet's secrets runbook. Values containing client secrets should be
random hexadecimal text without whitespace; the cookie key is different and must contain exactly 32 raw random bytes,
with no trailing newline.

| Secret | Contents | Recipients |
|---|---|---|
| `shared/kanidm-devbox-sites-login.age` | The confidential Kanidm client's secret | Sign-in host, agent-sites host and admins |
| `shared/kanidm-devbox-sites-login-provisioner.age` | The provisioning service account's writable API token | Agent-sites host and admins |
| `<host>/site-cookie-key.age` | oauth2-proxy's 32-byte cookie key | Agent-sites host and admins |
| `<host>/site-dex-client.age` | The shared Dex/oauth2-proxy client secret | Agent-sites host and admins |
| `<host>/site-forgejo-client-secret.age` | Forgejo OAuth application secret | Agent-sites host and admins |
| `<host>/site-forgejo-token.age` | Read-only Forgejo token for user lookup where the instance requires authentication; no particular user scope is required | Agent-sites host and admins |
| `<host>/site-github-client-secret.age` | GitHub OAuth application secret | Agent-sites host and admins |
| `<host>/site-github-token.age` | GitHub token used for public user lookup; no repository or account permissions are needed | Agent-sites host and admins |

The Kanidm module declares the `devbox-sites-login` client and its Dex callback. Do not create another Kanidm client
for the sites. The shared client secret is rotated according to the Kanidm runbook, then loaded here by restarting:

```sh
systemctl restart dex-login-environment.service dex.service
```

On the sign-in host, give the existing provisioning service account the read access needed to resolve a person's
short name, then issue a writable API token. Run these commands in an administrative Kanidm session and put the token
directly into its shared agenix file without printing it into a log or chat:

```sh
kanidm group add-members idm_people_pii_read \
  devbox-sites-login-provisioner --name idm_admin
kanidm service-account api-token generate -w \
  --name idm_admin devbox-sites-login-provisioner provisioning
```

The service account's onboarding role permits person creation and credential resets; it grants no service-group
membership. Revoke and replace the API token when it may have been exposed. Existing sign-ins do not depend on it.

## Resolve and invite a visitor

The sites service resolves a visitor when they are named and stores the resulting stable account identity. The same
operation is available for inspection or repair:

```sh
site-login resolve github GITHUB_LOGIN
site-login resolve forgejo FORGEJO_LOGIN
site-login resolve kanidm KANIDM_SHORT_NAME
```

The output is respectively `github-<number>`, `forgejo-<number>` or `kanidm-<uuid>`. That value, rather than the
mutable name supplied on the command line, is what belongs in a site's viewer map.

If none of the three accounts exists, create a Kanidm person and issue a one-day enrolment link:

```sh
site-login create-person ACCOUNT DISPLAY_NAME
site-login reset-link ACCOUNT
```

The person is created in no service group. The reset command prints only the public Kanidm reset URL. Send it to the
site owner's notices room for private forwarding, never to the site or an agent session. The link works once and
allows enrolment of a passkey, or a password with a one-time code. A new link is required after expiry.

Normally `site-sync` invokes the provisioning command. Do not edit its generated maps or register callbacks by hand.
For repair, its restricted operations are also available directly:

```sh
site-login register-site SITE
site-login unregister-site SITE
```

These update only the single Dex client's callback list; unregistering a site does not delete any person's account.

## Remove access

Remove the person from every site's viewer list through the sites service. The next request is then refused even if
their browser still has a valid cookie. Remove their own sites separately when that is intended.

Deleting or suspending a Kanidm person stops only new Kanidm sign-ins. It neither removes them from viewer lists nor
revokes an oauth2-proxy cookie, and it has no effect on GitHub or Forgejo accounts. There is no per-person cookie
revocation. Replacing `site-cookie-key.age` and restarting `oauth2-proxy.service` invalidates every sites session and
is therefore an emergency, fleet-wide sign-out rather than a routine removal step.

## State, recovery and outages

| State | Treatment |
|---|---|
| Dex's SQLite database | Contains only the proxy client and callbacks derived from the live sites register; not backed up |
| Public and viewer maps | Regenerated by the sites service; not backed up |
| oauth2-proxy sessions | Held in browsers; there is no server-side session store |
| Provisioning and connector credentials | Remain in agenix and are restored with the configuration |

After reinstalling the agent-sites host, restore its secrets through the normal secrets procedure, start the
configuration and run:

```sh
systemctl start site-sync.service
```

Registration recreates Dex's client and callbacks from the live register. Do not restore a database from another
identity provider into Dex.

An unexpired cookie continues to authorize requests while Dex or the original connector is unavailable. New sign-ins
require Dex and the selected connector. A GitHub outage fails GitHub sign-in and new GitHub-name resolution alone;
Forgejo and Kanidm remain selectable, and ordinary visits do not call GitHub. There is no password login or fallback
identity provider beside these three connectors.
