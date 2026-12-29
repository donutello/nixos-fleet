#!/usr/bin/env bash
# Builds one group of the flake's checks. With --list, prints their names instead.
set -euo pipefail

group=$1
names=$(nix eval --raw .#checks.x86_64-linux --apply 'c: builtins.concatStringsSep "\n" (builtins.attrNames c)')
named='^(units|router|vpn|mcp)-'

case $group in
  units) selected=$(grep '^units-' <<<"$names") ;;
  router) selected=$(grep '^router-' <<<"$names") ;;
  vpn) selected=$(grep '^vpn-' <<<"$names") ;;
  mcp) selected=$(grep '^mcp-' <<<"$names") ;;
  rest) selected=$(grep -vE "$named" <<<"$names") ;;
  *)
    echo "unknown group: $group" >&2
    exit 1
    ;;
esac

if [[ ${2-} == --list ]]; then
  printf '%s\n' "$selected"
  exit
fi

mapfile -t installables < <(sed 's/^/.#checks.x86_64-linux./' <<<"$selected")
nix build --no-link --keep-going --print-build-logs "${installables[@]}"
