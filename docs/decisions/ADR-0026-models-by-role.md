# ADR-0026: code asks for a role, not a model

status: accepted
date: 2026-12-23

## Context

Agents' tools call language models for many jobs, and the models change faster than the tools. A tool that names its
model is edited whenever the model is swapped, and its reader can't tell what job the model does.

## Decision

- Code that asks a model names a role, the job it asks for (a writer, a checker, a reader). One file maps each role to a
  model and the endpoint that serves it.
- No model, provider or endpoint is named in code, units, paths or variables.
- People edit the map. No tool moves a role to another model by itself.

## Consequences

- Swapping a model is one edit, and every tool follows it.
- Tools that ask for the same job share its model.
- A tool can't rely on one model's quirks.

## Rejected options

- **Each tool picks its model.** Each gets the model best for it, but a swap is an edit in every tool, and a name left
  behind in one goes unnoticed.
