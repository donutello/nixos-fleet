# config-builds main   builds every machine from main when main has moved
# config-builds lock   moves flake.lock, and pushes it to main once everything built with it

mode=$1
state=$STATE_DIRECTORY
checkout=$state/checkout
links=$state/systems

export GIT_SSH_COMMAND="ssh -o BatchMode=yes -o IdentitiesOnly=yes -i $CREDENTIALS_DIRECTORY/key"

fetch() {
  git -C "$checkout" fetch --quiet "$REPOSITORY" main
  git -C "$checkout" checkout --quiet --force --detach FETCH_HEAD
  git -C "$checkout" clean --quiet -ffdx
}

build() {
  # A lock that lacks something fails here, as it would on the servers, instead of being filled in for this run alone.
  nix flake check --no-update-lock-file "$checkout"
  local hosts host
  hosts=$(nix eval --raw --no-update-lock-file "$checkout#nixosConfigurations" --apply 'hosts: toString (builtins.attrNames hosts)')
  [ -n "$hosts" ]
  for host in $hosts; do
    # Nix moves the link only once the system is complete, so the cache keeps the last good one. It must be made under
    # its final name: the collector knows it by that.
    nix build --no-update-lock-file --out-link "$links/$host" \
      "$checkout#nixosConfigurations.$host.config.system.build.toplevel"
  done
}

mkdir -p "$checkout" "$links"
git -C "$checkout" init --quiet

# One run at a time: both write the same checkout and links.
exec 9>"$state/lock"
flock 9

fetch
commit=$(git -C "$checkout" rev-parse HEAD)

if [ "$mode" = main ]; then
  [ "$commit" != "$(cat "$state/built" 2>/dev/null)" ] || exit 0
  # A commit that failed isn't built again every few minutes; the run still fails, so the alert stands until main moves.
  if [ "$commit" = "$(cat "$state/failed" 2>/dev/null)" ]; then
    echo "$commit has already failed to build"
    exit 1
  fi
  # Only a build that failed is remembered: one that was cut off runs again.
  set -E
  trap 'echo "$commit" >"$state/failed"' ERR
  build
  trap - ERR
  echo "$commit" >"$state/built"
  rm -f "$state/failed"
  exit 0
fi

for attempt in 1 2; do
  nix flake update --flake "$checkout"
  build
  if git -C "$checkout" diff --quiet -- flake.lock; then
    echo "The lock is already current."
  else
    git -C "$checkout" commit --quiet --message "flake.lock: nightly update" -- flake.lock
    if ! git -C "$checkout" push --quiet "$REPOSITORY" HEAD:main; then
      # Someone merged meanwhile: what was built isn't what main would become, so start over from the new main.
      [ "$attempt" = 1 ] || exit 1
      fetch
      continue
    fi
  fi
  git -C "$checkout" rev-parse HEAD >"$state/built"
  rm -f "$state/failed"
  exit 0
done
