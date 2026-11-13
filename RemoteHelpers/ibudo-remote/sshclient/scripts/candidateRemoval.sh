set -f
directory="$HOME/.ibudo/bin/ibudo-remote/$1/$2"
for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$directory"; do
  [ -d "$checked" ] && [ ! -L "$checked" ] || exit 0
done
case "$3" in
  ibudo-upload-????????????????????????????????)
    nonce=${3#ibudo-upload-}
    case "$nonce" in *[!0-9a-f]*) exit 0 ;; esac ;;
  *) exit 0 ;;
esac
candidate="$directory/$3"
[ -f "$candidate" ] && [ ! -L "$candidate" ] || exit 0
rm -f "$candidate" || true
exit 0
