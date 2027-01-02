# BASH_ENV of an agent session: each shell the agent opens for a command loads its folder's environment, since one
# agent process serves several folders. Only `bash -c` is such a shell. A program that is itself a bash script, as an
# agent's launcher can be, reads this first too, and must pass BASH_ENV on.
[ -n "${BASH_EXECUTION_STRING-}" ] || return 0
# What the command starts inherits the environment, and direnv reads .envrc with bash, which would come back here.
unset BASH_ENV
eval "$(PROJECT_REFRESHED=1 @direnv@ export bash 2>/dev/null)"
