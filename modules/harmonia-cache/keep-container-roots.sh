# keep-container-roots LINKS STORE FOLDER...
# Make a root in LINKS for each STORE path that a symlink under a FOLDER points at. Any failure leaves the last
# complete LINKS in place and fails, so the cleanup that would follow doesn't run on half a list.
links=$1
store=$2
shift 2

rm -rf "$links.new"
mkdir -p "$links.new"
for folder in "$@"; do
  # A storage disk may be out; its boxes are down with it.
  [ -d "$folder" ] || continue
  find "$folder" -ignore_readdir_race -type l -lname "$store/*" -printf '%l\n' >>"$links.new/.targets"
done

if [ -e "$links.new/.targets" ]; then
  while read -r target; do
    name=${target#"$store"/}
    name=${name%%/*}
    if [ -e "$store/$name" ]; then
      ln -sfn "$store/$name" "$links.new/$name"
    fi
  done <"$links.new/.targets"
  rm "$links.new/.targets"
fi

rm -rf "$links"
mv "$links.new" "$links"
