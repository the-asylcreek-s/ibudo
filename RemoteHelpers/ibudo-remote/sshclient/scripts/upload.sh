set -f
umask 077
directory=$HOME
for component in .ibudo bin ibudo-remote "$1" "$2"; do
  next="$directory/$component"
  [ ! -L "$next" ] || exit 1
  if [ ! -d "$next" ]; then mkdir "$next" || exit 1; fi
  [ -d "$next" ] && [ ! -L "$next" ] || exit 1
  directory=$next
done
candidate="$directory/$3"
mkdir -p "$directory" || exit 1
trap 'rm -f "$candidate"' 0 1 2 3 15
cat > "$candidate" || exit 1
chmod 600 "$candidate" || exit 1
trap - 0 1 2 3 15
