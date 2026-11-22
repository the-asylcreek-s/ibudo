set -f
integration_ready() {
  uid=$(id -u) || return 1
  integration="$home/.ibudo/shell-integration"
  lock="$home/.ibudo/.shell-integration-bootstrap.lock"
  [ ! -e "$lock" ] && [ ! -L "$lock" ] || return 1
  for checked in "$home/.ibudo" "$home/.ibudo/bin" "$home/.ibudo/bin/ibudo-remote" "$home/.ibudo/bin/ibudo-remote/$version" "$directory" "$integration"; do
    [ -d "$checked" ] && [ ! -L "$checked" ] || return 1
    mode=$(find "$checked" -prune -type d -user "$uid" -perm 0700 -exec printf x \;) || return 1
    [ "$mode" = x ] || return 1
  done
  reporter="$directory/ibudo-remote-$digest"
  for checked in "$installed" "$reporter"; do
    [ -f "$checked" ] && [ ! -L "$checked" ] && [ -x "$checked" ] || return 1
    mode=$(find "$checked" -prune -type f -user "$uid" -perm 0755 -exec printf x \;) || return 1
    [ "$mode" = x ] || return 1
  done
  actual=$("$reporter" self-check --format json 2>/dev/null; status=$?; printf '__ibudo_status_%s' "$status")
  expected="$expected_self_check
__ibudo_status_0"
  [ "$actual" = "$expected" ] || return 1
  for shell in bash zsh session; do
    target="$integration/ibudo.$shell"
    [ -f "$target" ] && [ ! -L "$target" ] || return 1
    mode=$(find "$target" -prune -type f -user "$uid" -perm 0600 -exec printf x \;) || return 1
    [ "$mode" = x ] || return 1
    size=$(wc -c < "$target") || return 1
    [ "$size" -le 65536 ] || return 1
    rendered=$(printf '%s\0%s\0' "$shell" "$reporter" | "$reporter" internal-render-shell-integration 2>/dev/null; status=$?; printf '__ibudo_status_%s' "$status")
    case "$rendered" in *__ibudo_status_0) ;; *) return 1 ;; esac
    printf '%s' "${rendered%__ibudo_status_0}" | cmp - "$target" >/dev/null 2>&1 || return 1
  done
  [ ! -e "$lock" ] && [ ! -L "$lock" ]
}
os=$(uname -s) || exit 1
arch=$(uname -m) || exit 1
case "$os:$arch" in
  Linux:x86_64|Linux:amd64) platform=linux-amd64 ;;
  Linux:aarch64|Linux:arm64) platform=linux-arm64 ;;
  Darwin:arm64) platform=darwin-arm64 ;;
  *) platform=unsupported ;;
esac
home=${HOME-}
case "$home" in /*) ;; *) exit 1 ;; esac
for directory in "$home/.ibudo" "$home/.ibudo/bin" "$home/.ibudo/bin/ibudo-remote" "$home/.ibudo/bin/ibudo-remote/$1" "$home/.ibudo/bin/ibudo-remote/$1/$platform"; do
  if [ -e "$directory" ]; then
    [ -d "$directory" ] && [ ! -L "$directory" ] || exit 1
  fi
done
printf '%s\0%s\0%s\0' "$os" "$arch" "$home"
version=$1
directory="$home/.ibudo/bin/ibudo-remote/$version/$platform"
installed="$directory/ibudo-remote"
captured=
if [ -f "$installed" ] && [ ! -L "$installed" ] && [ -x "$installed" ]; then
  captured=$("$installed" self-check --format json 2>/dev/null; status=$?; printf '__ibudo_probe_status_%s' "$status")
  marker=__ibudo_probe_status_0
  case "$captured" in
    *"$marker") printf '%s' "${captured%"$marker"}" ;;
  esac
fi
ready=0
shift
while [ "$#" -ge 3 ]; do
  if [ "$1" = "$platform" ]; then
    digest=$2
    expected_self_check=$3
    expected_probe="$expected_self_check
__ibudo_probe_status_0"
    if [ "$captured" = "$expected_probe" ] && integration_ready; then ready=1; fi
    break
  fi
  shift 3
done
printf '\0%s\0' "$ready"
