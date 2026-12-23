# ADR-0017: people sign in once, through Kanidm

status: accepted
date: 2026-12-23

## Context

The same people use most of the fleet's services. Every login form of its own is one more password to keep and one more
place to remove someone from, and a passkey has to be registered somewhere every service trusts.

## Decision

- People sign in to every web service through Kanidm, over OpenID Connect. A service keeps no password login or
  sign-up of its own beside it, and there is no fallback login.
- An admin makes each person in Kanidm by hand. One group per service says who may use it, and one more who
  administers it.
- A service makes a person's account at their first sign-in, under their Kanidm name, and its admins from its admin
  group.
- After the sign-in a service keeps its own session for as long as its own settings say, and keeps no Kanidm token to
  check again.
- An app that can't sign in through a browser gets a password of its own from the service, for that app alone.
- Accounts from outside the fleet never reach Kanidm or a service.

## Consequences

- A person has one passkey or password for every service, and removing them in Kanidm stops their new sign-ins
  everywhere at once.
- An open session lives out its own length after its person is removed, unless the service ends it.
- While Kanidm is down, nobody signs in anew, and open sessions keep working.

## Rejected options

- **A login per service.** No service depends on another, but each keeps its own copy of every password, and removing
  someone takes a visit to each.
- **LDAP behind each service's own form.** One store of accounts, but every service sees the password, and a passkey
  can't pass through a form.
- **One provider for people and outside accounts alike.** One program less, but a visitor who signs in with an outside
  account then holds an account in the provider every service trusts.
