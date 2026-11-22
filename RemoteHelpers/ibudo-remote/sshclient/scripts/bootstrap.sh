set -f
directory="$HOME/.ibudo/bin/ibudo-remote/$1/$2"
for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$directory"; do
  [ -d "$checked" ] && [ ! -L "$checked" ] || exit 1
done
candidate="$directory/$3"
installed="$directory/ibudo-remote"
trap 'rm -f "$candidate"' 0 1 2 3 15
[ -f "$candidate" ] && [ ! -L "$candidate" ] || exit 1
chmod 700 "$candidate" || exit 1
actual=$("$candidate" self-check --format json; status=$?; printf '__ibudo_status_%s' "$status")
expected="$4
__ibudo_status_0"
[ "$actual" = "$expected" ] || exit 78
chmod 755 "$candidate" || exit 1
if [ -L "$installed" ] || { [ -e "$installed" ] && [ ! -f "$installed" ]; }; then
  rm -f "$installed" || exit 1
fi
[ ! -L "$installed" ] || exit 1
if [ -e "$installed" ]; then [ -f "$installed" ] || exit 1; fi
mv -f "$candidate" "$installed" || exit 1
trap - 0 1 2 3 15
