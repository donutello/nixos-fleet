# ADR-0025: tool servers listen on no network

status: accepted
date: 2026-12-23

## Context

Agents get tools from MCP servers. A tool server that listens on a network port answers anything that reaches the port, so every
caller would need a login of its own.

## Decision

- An MCP server listens on no network port. The agent that uses it starts it as a child process, under the agent's own user, and
  talks to it over the child's standard input and output.
- A helper that a server keeps running listens on a socket in a folder that only its user can open.
- What a server stores is readable only by the user it runs as.

## Consequences

- Nothing else on the machine, and nothing outside it, can call a tool, and no tool needs a login of its own.
- Each agent starts its own copy of a server, so two agents share nothing but files, and a server's start-up is paid per session.

## Rejected options

- **One shared server per machine, over HTTP.** It starts once for every agent, but it would need logins of its own, and every
  service on the machine could reach it.
- **Tools written into the agent program.** Nothing to start, but each agent program would carry a fork.
