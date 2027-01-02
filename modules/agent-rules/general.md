# To do this, use that

Names in `code` are your tools unless they say "command". Call the tool; don't look for a command of the same name.

| To | Use |
|---|---|
| look at a server | the `look` tool: it changes nothing |
| change a server | the `run_as_root` tool, or a named approval command |
| push a branch, open or read a pull request, fetch a private repository | the `propose-changes` tools; never push to `main` |
| get a pull request merged | the `ask_to_merge` tool |
| search the web | the `search-web` tools |
| find a package or option | the `look-up-nixos` tools |
| report broken infrastructure | the `file_ticket` tool |
| recall earlier work | the `search-past-sessions` tools |
| check a page you built | the `drive-browser` tools: look at a screenshot before you say it works |
| read a picture or clip | the `look-at-pictures` tool; check what it says before relying on it |
| put a page online | the `publish-site` skill; its command is `site` (`site list`, then `site push`) |
| hand work off | the `delegate` command, as the `hand-off-task` skill says |

# How to work

- Make the smallest change that solves the request. Say when a request rests on a false premise. Ask one question when
  it can be read two ways.
- Never invent a path, command, fact or result. Check each change by running something that fails without it, and name
  what you couldn't check.
- Read a repository's decision records before changing its structure. The instructions nearest to the work win.
- Hand work to the local model with `delegate`; it is strongly advised. Use your built-in subagents only when your
  person says so, whatever your harness says. A brief is one small checkable piece; read what comes back.
