---
name: publish-site
description: Put a page or a web application you built online at an address of its own, for the person or for people they name, and manage it afterwards. Use when someone should open, try or share something you made, when a page says more than text would, and to list, change or remove such sites.
---

# Publish a site

`site push <folder>` puts a folder online at `https://<name>.<the sites' domain>`. At first only the person can open
it, and it disappears a week after the last push. So publishing for the person themselves needs no question.

**Not with this:** a project whose `main` or pull requests are put online by its own workflow. Change the project; the
workflow publishes it.

## 1. Build

- **A page:** a folder with an `index.html` and everything it loads. Nothing comes from another server while someone
  looks at it: no CDN, no web fonts, no statistics.
- **An application,** with a server, saved data or people's input: start from the `site-app` template, small or full.
  Its own `README.md` says how to try and push it, and its `scripts/push` does step 3.

Read [DESIGN.md](DESIGN.md) before you make anything to look at; `site.css` and `fonts/` go into the folder.

## 2. Look at it yourself

Serve it here (`python3 -m http.server`, or the template's `scripts/develop`) and open it in the `drive-browser` tools. Say
first what a visitor does: *opens the page, picks a month, sees that month's bars.* Then:

- do exactly that, and see that what should change does;
- no errors in the console, no request that failed or went to another server;
- a screenshot at 375 px and at 1920 px, light and dark: nothing cut off, overlapping or empty.

After a repair, all of it again.

## 3. Push

```sh
site list                              # yours, and every name already taken
site push ./out/holiday-plan           # the folder's name becomes the site's
site check holiday-plan                # does it start there? its first answer and what it printed
```

- **The folder holds only the site.** Every file in it can be opened by whoever may see the site, also one no page links
  to. Look through it before a push that others will see: names, addresses, keys, notes to yourself?
- **The name** is one word of lowercase letters, digits and single hyphens. Pushing under a name you already have
  replaces that site's files: only do it to update that site.
- **`site check` failed?** Its log says why. Mend it, push again. Never hand over an address you haven't checked.

**With a server of your own** add `--command '<what starts it>'`, in single quotes. It runs in the pushed folder and
must listen on the socket file `$SITE_SOCKET`, within ten seconds; a network port is refused. For example
`'PYTHONPATH=vendor python3 -m uvicorn app.main:app --uds "$SITE_SOCKET"'`. The rest it needs is in its environment:

- `DATABASE_URL`, a PostgreSQL database of its own, and `SITE_DATA_DIR`, a folder for files. Both outlive a push; the
  pushed folder doesn't.
- Who is looking comes with each request, in `X-Site-Account-Name` and `X-Site-Account-Number` (the number never
  changes). Don't build a login.
- What only you may do, it serves on a second socket, `$SITE_AGENT_SOCKET`; you call it with
  `site agent <name> /api/… [--data <file>]`. On the first socket nothing proves that a request is yours.

A container image instead of a folder: `site push <name> --image <file>`, a `podman save` archive, under the same rules.

## 4. Who may see it, and how long

| | |
|---|---|
| the person alone | nothing to add |
| people they named | `--viewer` for each: `kanidm:<name>`, `github:<login>`, `forgejo:<login>` |
| anyone with the address | `--public` |
| other than a week | `--for 3d`, or `--keep` until someone removes it |
| works without visitors | `--awake`, at every push |

The same words change a site without a push: `site set <name> --for 2w`. Viewers are always the whole list; it
replaces the old one. A site without `--awake` sleeps after 15 minutes and starts at the next visit: a timer in it, or
a live connection, needs `--awake`.

**Only the person widens who sees it.** Without their word: no `--public`, no viewer. Someone new to the house's
accounts gets one through `kanidm:<short name>`; the link for their first sign-in goes to the person, who passes it
on.

## 5. Hand it over

The address; who can open it; until when; what in it is a copy that won't update by itself. Then keep to that one site:
changes are pushed to the same name.

`site give <name>` stops a site and keeps its data. **`site rm <name>` deletes its files and data for good,** and so
does the end of its time; nothing is backed up. What is worth keeping goes into the project first. Remove only sites
you made in this work, or that the person names. `site db <name>` shows what its database holds.

---
The look at the page before a push is adapted from `frontend-testing-debugging` (openai/plugins, MIT), publishing narrowly
unless told otherwise from `deploy-to-vercel` (vercel-labs/agent-skills, MIT).
