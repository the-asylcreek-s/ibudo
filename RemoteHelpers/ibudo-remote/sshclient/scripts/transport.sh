set -f
for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$HOME/.ibudo/bin/ibudo-remote/$1/$2"; do
  [ -d "$checked" ] && [ ! -L "$checked" ] || exit 1
done
helper="$HOME/.ibudo/bin/ibudo-remote/$1/$2/ibudo-remote"
exec "$helper" serve --stdio --transport "$3"
