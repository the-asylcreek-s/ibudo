unset IBUDO_REMOTE_CWD_CHANNEL
[ -f "$HOME/.hushlogin" ] || cat /run/motd.dynamic /etc/motd 2>/dev/null
# macOS sets no locale for SSH sessions. zsh then counts the bytes of a non-ASCII prompt and draws over it.
if [ -z "${LC_ALL-}${LC_CTYPE-}${LANG-}" ]; then
  for name in C.UTF-8 en_US.UTF-8; do
    if [ "$(LC_ALL=$name locale charmap 2>/dev/null)" = UTF-8 ]; then
      export LC_CTYPE="$name"
      break
    fi
  done
fi
locator=$1
shift
launcher="$HOME/.ibudo/shell-integration/ibudo.session"
uid=$(id -u)
started=$(date +%s)
deadline=$((started + 30))
installing=$started
while [ "$(date +%s)" -lt "$deadline" ]; do
  now=$(date +%s)
  if [ -n "$(find "$HOME/.ibudo/.shell-integration-bootstrap.lock" "$HOME"/.ibudo/bin/ibudo-remote/*/*/ibudo-upload-* -prune -mmin -2 2>/dev/null | head -n 1)" ]; then
    installing=$now
  fi
  if [ -f "$launcher" ] && [ ! -L "$launcher" ] && \
grep -q '^IBUDO_SESSION_BOOTSTRAP_VERSION=3$' "$launcher" && \
[ "$(find "$HOME/.ibudo/shell-integration" -prune -type d -user "$uid" -perm 0700 -exec printf x \; 2>/dev/null)" = x ] && \
[ "$(find "$launcher" -prune -type f -user "$uid" -perm 0600 -exec printf x \; 2>/dev/null)" = x ]; then
    current=
    [ "$#" -gt 0 ] || current=1
    for digest do
      if grep -qF "/ibudo-remote-$digest'" "$launcher"; then current=1; break; fi
    done
    if [ -n "$current" ] || [ "$now" -ge $((installing + 3)) ] || [ "$now" -ge $((started + 20)) ]; then
      exec /bin/sh "$launcher" "$locator" "$deadline"
    fi
  fi
  sleep 0.1
done
exec "${SHELL:-/bin/sh}" -l
