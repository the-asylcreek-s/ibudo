set +f
LC_ALL=C
export LC_ALL
root="$HOME/.ibudo/bin/ibudo-remote"
active=$1
platform=$2
marker_nonce=$3
removed=0
previous=
previous_marker=

exists() { [ -e "$1" ] || [ -L "$1" ]; }
safe_component() {
  case "$1" in ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;; *) return 0 ;; esac
}
safe_nonce() {
  case "$1" in
    ????????????????????????????????)
      case "$1" in *[!0-9a-f]*) return 1 ;; *) return 0 ;; esac ;;
    *) return 1 ;;
  esac
}
safe_digest() {
  case "$1" in
    ????????????????????????????????????????????????????????????????)
      case "$1" in *[!0-9a-f]*) return 1 ;; *) return 0 ;; esac ;;
    *) return 1 ;;
  esac
}
safe_platform() {
  case "$1" in linux-amd64|linux-arm64|darwin-arm64) return 0 ;; *) return 1 ;; esac
}
valid_marker() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  mode=$(find "$1" -prune -type f -perm 0600 -exec printf x \;) || return 1
  [ "$mode" = x ] || return 1
  value=$(cat "$1"; printf x) || return 1
  [ "$value" = 'ibudo-remote-success-v1
x' ]
}
valid_helper() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  mode=$(find "$1" -prune -type f -perm 0755 -exec printf x \;) || return 1
  [ "$mode" = x ]
}
safe_platform_tree() {
  directory=$1
  [ -d "$directory" ] && [ ! -L "$directory" ] || return 1
  helper_seen=0
  for entry in "$directory"/* "$directory"/.[!.]* "$directory"/..?*; do
    exists "$entry" || continue
    name=${entry##*/}
    case "$name" in
      ibudo-remote)
        valid_helper "$entry" || return 1
        helper_seen=1 ;;
      ibudo-remote-*)
        digest=${name#ibudo-remote-}
        safe_digest "$digest" && valid_helper "$entry" || return 1 ;;
      .ibudo-success)
        valid_marker "$entry" || return 1 ;;
      ibudo-upload-*)
        nonce=${name#ibudo-upload-}
        safe_nonce "$nonce" && [ -f "$entry" ] && [ ! -L "$entry" ] || return 1 ;;
      .ibudo-success-*.tmp)
        nonce=${name#.ibudo-success-}
        nonce=${nonce%.tmp}
        safe_nonce "$nonce" && [ -f "$entry" ] && [ ! -L "$entry" ] || return 1 ;;
      *) return 1 ;;
    esac
  done
  [ "$helper_seen" -eq 1 ]
}
safe_app_tree() {
  app=$1
  [ -d "$app" ] && [ ! -L "$app" ] || return 1
  platform_seen=0
  for child in "$app"/* "$app"/.[!.]* "$app"/..?*; do
    exists "$child" || continue
    name=${child##*/}
    safe_platform "$name" || return 1
    safe_platform_tree "$child" || return 1
    platform_seen=1
  done
  [ "$platform_seen" -eq 1 ]
}
successful_install() {
  app=$1
  safe_app_tree "$app" || return 1
  target="$app/$platform"
  [ -d "$target" ] && [ ! -L "$target" ] || return 1
  valid_helper "$target/ibudo-remote" || return 1
  valid_marker "$target/.ibudo-success"
}
remove_safe_app() {
  app=$1
  safe_app_tree "$app" || return 1
  for directory in "$app"/* "$app"/.[!.]* "$app"/..?*; do
    exists "$directory" || continue
    for entry in "$directory"/* "$directory"/.[!.]* "$directory"/..?*; do
      exists "$entry" || continue
      [ -f "$entry" ] && [ ! -L "$entry" ] || return 1
      rm -f "$entry" || return 1
    done
    rmdir "$directory" || return 1
  done
  rmdir "$app"
}

for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$root"; do
  [ -d "$checked" ] && [ ! -L "$checked" ] || exit 0
done
safe_component "$active" && safe_platform "$platform" && safe_nonce "$marker_nonce" || exit 0
active_app="$root/$active"
active_platform="$active_app/$platform"
safe_app_tree "$active_app" || exit 0
[ -d "$active_platform" ] && [ ! -L "$active_platform" ] || exit 0
valid_helper "$active_platform/ibudo-remote" || exit 0
marker="$active_platform/.ibudo-success"
marker_temp="$active_platform/.ibudo-success-$marker_nonce.tmp"
if exists "$marker" && { [ ! -f "$marker" ] || [ -L "$marker" ]; }; then exit 0; fi
exists "$marker_temp" && exit 0
umask 077
(set -C; printf 'ibudo-remote-success-v1\n' > "$marker_temp") || exit 0
chmod 600 "$marker_temp" || { rm -f "$marker_temp"; exit 0; }
mv -f "$marker_temp" "$marker" || { rm -f "$marker_temp"; exit 0; }

for path in "$root"/* "$root"/.[!.]* "$root"/..?*; do
  exists "$path" || continue
  [ -d "$path" ] && [ ! -L "$path" ] || continue
  name=${path##*/}
  safe_component "$name" || continue
  [ "$name" = "$active" ] && continue
  version=$name
  successful_install "$path" || continue
  candidate_marker="$path/$platform/.ibudo-success"
  if [ -z "$previous" ] || [ -n "$(find "$candidate_marker" -prune -newer "$previous_marker" -print)" ]; then
    previous=$version
    previous_marker=$candidate_marker
  fi
done

for path in "$root"/* "$root"/.[!.]* "$root"/..?*; do
  [ "$removed" -lt 8 ] || break
  exists "$path" || continue
  [ -d "$path" ] && [ ! -L "$path" ] || continue
  name=${path##*/}
  safe_component "$name" || continue
  [ "$name" = "$active" ] && continue
  [ "$name" = "$previous" ] && continue
  remove_safe_app "$path" && removed=$((removed + 1))
done
exit 0
