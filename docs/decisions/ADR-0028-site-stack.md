# ADR-0028: every site is built the same way

status: accepted
date: 2026-12-23

## Context

Agents build websites for people: tools, pages for a person's own work, previews of projects. People read and keep what agents write, and
an agent spends its context on every line it reads. A site that picks its own stack is learned anew by everyone who
touches it.

## Decision

- A site with a server is FastAPI, with typed requests and replies, and a Svelte front end in TypeScript, built by Vite
  into plain files that the server hands out. The front end's types are made from the server's API description.
- What a site keeps is in its own PostgreSQL database, reached with psycopg. Live updates reach the page as server-sent
  events.
- There is no UI kit and no ORM: plain CSS from the shared style, and plain SQL.
- Every site carries the shared style's real files, copied in when it is built, and draws its charts and diagrams from
  data with the template's libraries.
- A page that needs no server of its own stays one HTML file with the shared style, with no build.
- A new site starts from the template, which sets all of this up.

## Consequences

- Whoever knows one site knows them all, and a renamed field fails the build rather than the page.
- Every site looks alike, and a change to the style reaches them all.
- A site needs a build step, with Node at build time.

## Rejected options

- **React.** The most widely known, but the same screen takes more code to read than in Svelte.
- **Plain HTML pages only.** No build, but the agent can't answer on the page, and nothing is kept between visits.
- **A stack per site.** Each fits its job, but each is learned and kept up on its own.
- **An ORM.** Less SQL to write, but one more layer between the reader and what the database does.
