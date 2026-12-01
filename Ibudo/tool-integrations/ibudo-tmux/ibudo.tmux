#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

remote_clients() (
  root="$HOME/.ibudo"
  IBUDO_REMOTE_TOOL_DEBUG=
  case "$plugin_root" in
    "$root/integrations/dev/ibudo-tmux")
      root="$root/dev"
      IBUDO_REMOTE_TOOL_DEBUG=1
      ;;
  esac
  export IBUDO_REMOTE_TOOL_DEBUG
  helper="$root/tool-helper"
  [ -x "$helper" ] || return 0
  uid="$(id -u)" || return 0
  # Validate before executing the helper; remote hosts need no Ruby runtime.
  [ "$(find "$root" -prune -type d -user "$uid" \
    ! -perm -0040 ! -perm -0020 ! -perm -0010 \
    ! -perm -0004 ! -perm -0002 ! -perm -0001 \
    -exec printf x \; 2>/dev/null)" = x ] || return 0
  # The deployed helper is a symlink, so validate its regular-file target.
  [ "$(find -L "$helper" -prune -type f -user "$uid" \
    ! -perm -0020 ! -perm -0002 -exec printf x \; 2>/dev/null)" = x ] || return 0
  socket="${IBUDO_TMUX_SOCKET_PATH:-}"
  [ -n "$socket" ] || socket="$(tmux display-message -p '#{socket_path}' 2>/dev/null)"
  tmux -S "$socket" list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_tty}' 2>/dev/null |
  while IFS= read -r client; do
    [ -n "$client" ] || continue
    "$helper" internal-tmux-monitor "$socket" "$client" >/dev/null 2>&1 &
  done
)

if [ "${1:-}" = __remote ]; then
  remote_clients
  exit 0
fi
mapping_lock=""
mapping_lock_acquiring=0
mapping_lock_signal_status=""
runtime_lock=""
runtime_lock_acquiring=0
runtime_lock_signal_status=""
startup_lock=""
startup_lock_acquiring=0
startup_lock_signal_status=""

tmux_get() {
  tmux display-message -p "$1" 2>/dev/null || true
}

tmux_server() {
  if [ -n "${socket_path:-}" ]; then
    env -u TMUX -u TMUX_PANE tmux -S "$socket_path" "$@"
  else
    tmux "$@"
  fi
}

option_get() {
  tmux show-options -gqv "$1" 2>/dev/null || true
}

option_set() {
  tmux set-option -gq "$1" "$2" 2>/dev/null || true
}

option_unset() {
  tmux set-option -gu "$1" 2>/dev/null || true
}

option_default() {
  [ -n "$(option_get "$1")" ] || option_set "$1" "$2"
}

environment_get() {
  name="$1"
  target="${2:-}"
  if [ -n "$target" ]; then
    tmux_server show-environment -t "$target" "$name" 2>/dev/null
  else
    tmux show-environment -g "$name" 2>/dev/null
  fi |
    awk -v name="$name" 'index($0, name "=") == 1 { print substr($0, length(name) + 2); exit }'
}

process_environment_get() {
  pid="$1"
  name="$2"
  case "$pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  ps eww -p "$pid" 2>/dev/null |
    tr ' ' '\n' |
    awk -v name="$name" 'index($0, name "=") == 1 { print substr($0, length(name) + 2); exit }'
}

update_environment_include() {
  name="$1"
  current="$(option_get update-environment)"
  next="$(
    printf '%s\n%s\n' "$current" "$name" |
      awk '
        {
          for (i = 1; i <= NF; i++) {
            entry = $i
            gsub(/^["'\'']|["'\'']$/, "", entry)
            if (entry == "") {
              continue
            }
            if (!seen[entry]++) {
              values[++count] = entry
            }
          }
        }
        END {
          for (i = 1; i <= count; i++) {
            printf "%s%s", separator, values[i]
            separator = " "
          }
        }
      '
  )"
  case " $next " in
    *" $name "*) option_set update-environment "$next" ;;
  esac
}

include_ibudo_update_environment() {
  update_environment_include IBUDO_SOCKET_PATH
  update_environment_include IBUDO_NAMESPACE
  update_environment_include IBUDO_APP_BOOT_ID
  update_environment_include IBUDO_WORKSPACE_ID
  update_environment_include IBUDO_WORKSPACE_TAB_ID
  update_environment_include IBUDO_PANE_ID
}

hash_value() {
  printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
}

new_epoch() {
  hash_value "$1|$$|$(date +%s)|$(date +%N 2>/dev/null || true)"
}

acquire_mapping_lock() {
  lock_name="ibudo-tmux-mapping-$1"
  mapping_lock_acquiring=1
  if tmux wait-for -L "$lock_name" 2>/dev/null; then
    mapping_lock="$lock_name"
    mapping_lock_acquiring=0
    [ -z "$mapping_lock_signal_status" ] || exit "$mapping_lock_signal_status"
    return 0
  fi
  mapping_lock_acquiring=0
  [ -z "$mapping_lock_signal_status" ] || exit "$mapping_lock_signal_status"
  return 1
}

release_mapping_lock() {
  [ -n "$mapping_lock" ] || return 0
  tmux wait-for -U "$mapping_lock" 2>/dev/null || true
  mapping_lock=""
}

acquire_runtime_lock() {
  lock_name="ibudo-tmux-runtime"
  runtime_lock_acquiring=1
  if tmux wait-for -L "$lock_name" 2>/dev/null; then
    runtime_lock="$lock_name"
    runtime_lock_acquiring=0
    [ -z "$runtime_lock_signal_status" ] || exit "$runtime_lock_signal_status"
    return 0
  fi
  runtime_lock_acquiring=0
  [ -z "$runtime_lock_signal_status" ] || exit "$runtime_lock_signal_status"
  return 1
}

release_runtime_lock() {
  [ -n "$runtime_lock" ] || return 0
  tmux wait-for -U "$runtime_lock" 2>/dev/null || true
  runtime_lock=""
}

acquire_startup_lock() {
  startup_lock_acquiring=1
  if tmux wait-for -L ibudo-tmux-startup 2>/dev/null; then
    startup_lock=ibudo-tmux-startup
    startup_lock_acquiring=0
    [ -z "$startup_lock_signal_status" ] || exit "$startup_lock_signal_status"
    return 0
  fi
  startup_lock_acquiring=0
  [ -z "$startup_lock_signal_status" ] || exit "$startup_lock_signal_status"
  return 1
}

cleanup_locks() {
  release_mapping_lock
  release_runtime_lock
  [ -z "$startup_lock" ] || tmux wait-for -U "$startup_lock" 2>/dev/null || true
}

handle_signal() {
  signal_status="$1"
  if [ "$startup_lock_acquiring" = 1 ]; then
    startup_lock_signal_status="$signal_status"
    return 0
  fi
  if [ "$mapping_lock_acquiring" = 1 ]; then
    mapping_lock_signal_status="$signal_status"
    return 0
  fi
  if [ "$runtime_lock_acquiring" = 1 ]; then
    runtime_lock_signal_status="$signal_status"
    return 0
  fi
  exit "$signal_status"
}

trap cleanup_locks EXIT
trap 'handle_signal 129' HUP
trap 'handle_signal 130' INT
trap 'handle_signal 143' TERM

hold_acquired_lock() {
  [ -n "${IBUDO_TMUX_LOCK_READY_FILE:-}" ] || return 0
  printf '%s\n' "$1" >"$IBUDO_TMUX_LOCK_READY_FILE"
  while [ -e "${IBUDO_TMUX_LOCK_HOLD_FILE:-}" ]; do sleep 0.01; done
}

format_available() {
  output="$(tmux display-message -vp "#{$1}" 2>/dev/null || true)"
  printf '%s\n' "$output" | grep -F "format '$1' not found" >/dev/null 2>&1 && return 1
  printf '%s\n' "$output" | grep -F "format '$1' found:" >/dev/null 2>&1
}

client_format_available() {
  client="$(tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}' 2>/dev/null | sed -n '1p')"
  [ -n "$client" ] || return 1
  output="$(tmux display-message -vp -c "$client" "#{$1}" 2>/dev/null || true)"
  printf '%s\n' "$output" | grep -F "format '$1' not found" >/dev/null 2>&1 && return 1
  printf '%s\n' "$output" | grep -F "format '$1' found:" >/dev/null 2>&1
}

hook_format_available() {
  client="$(tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}' 2>/dev/null | sed -n '1p')"
  [ -n "$client" ] || return 1
  output="$(tmux display-message -vp -c "$client" "#{$1}" 2>/dev/null || true)"
  printf '%s\n' "$output" | grep -F "found #{}: $1" >/dev/null 2>&1
}

client_formats_probeable() {
  client="$(tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}' 2>/dev/null | sed -n '1p')"
  [ -n "$client" ] || return 0
  for format in client_tty client_name; do
    client_format_available "$format" || return 1
  done
  for format in hook_client hook_session hook_window hook_pane; do
    hook_format_available "$format" || return 1
  done
}

hook_env() {
  scope="$1"
  env="IBUDO_TMUX_HOOK_SCOPE=$scope IBUDO_TMUX_HOOK_CLIENT=#{q:hook_client} IBUDO_TMUX_HOOK_SESSION=#{q:hook_session} IBUDO_TMUX_HOOK_WINDOW=#{q:hook_window} IBUDO_TMUX_HOOK_PANE=#{q:hook_pane} IBUDO_TMUX_SOCKET_PATH=#{q:socket_path} IBUDO_TMUX_SERVER_PID=#{q:pid} IBUDO_TMUX_CLIENT_NAME=#{q:client_name} IBUDO_TMUX_CLIENT_TTY=#{q:client_tty} IBUDO_TMUX_SESSION_ID=#{q:session_id} IBUDO_TMUX_WINDOW_ID=#{q:window_id} IBUDO_TMUX_PANE_ID=#{q:pane_id} IBUDO_TMUX_PANE_TTY=#{q:pane_tty}"
  if client_format_available client_pid; then
    env="$env IBUDO_TMUX_CLIENT_PID=#{q:client_pid}"
  fi
  printf '%s' "$env"
}

hook_command() {
  script="$1"
  scope="$2"
  action="${3:-}"
  if [ "$scope" = client ]; then
    printf '[ '\''#{client_control_mode}'\'' != 1 ] && '
    [ "$action" != queue-register ] || printf 'IBUDO_TMUX_NEW_ATTACH=1 '
  fi
  if [ -n "$action" ]; then
    printf '%s '\''%s'\'' %s' "$(hook_env "$scope")" "$script" "$action"
  else
    printf '%s '\''%s'\''' "$(hook_env "$scope")" "$script"
  fi
}

bounded_env() {
  value="${1:-}"
  [ -n "$value" ] || return 1
  [ "${#value}" -le 512 ] || return 1
  IBUDO_TMUX_BOUND_VALUE="$value" ruby -e 'value = ENV.fetch("IBUDO_TMUX_BOUND_VALUE"); exit(value.match?(/[[:cntrl:]]/) ? 1 : 0)' || return 1
  printf '%s' "$value"
}

first_bounded() {
  for value in "$@"; do
    bounded_env "$value" && return 0
  done
  return 1
}

identity_commit() {
  ibudo_socket="$identity_socket"
  app_boot_id="$identity_app_boot"
  workspace_id="$identity_workspace"
  workspace_tab_id="$identity_workspace_tab"
  ibudo_pane_id="$identity_pane"
}

control_socket() {
  if [ -n "$1" ]; then
    bounded_env "$1"
  elif [ -n "$2" ]; then
    bounded_env "$("$plugin_root/bin/ibudo-tmux" discovery-socket "$2")"
  else
    return 1
  fi
}

identity_from_process() {
  pid="$1"
  [ -n "$pid" ] || return 1
  identity_socket="$(control_socket "$(process_environment_get "$pid" IBUDO_SOCKET_PATH)" "$2")" || return 1
  identity_app_boot="$(bounded_env "$(process_environment_get "$pid" IBUDO_APP_BOOT_ID)")" || return 1
  identity_workspace="$(bounded_env "$(process_environment_get "$pid" IBUDO_WORKSPACE_ID)")" || return 1
  identity_workspace_tab="$(bounded_env "$(process_environment_get "$pid" IBUDO_WORKSPACE_TAB_ID)")" || return 1
  identity_pane="$(bounded_env "$(process_environment_get "$pid" IBUDO_PANE_ID)")" || return 1
  identity_commit
}

identity_from_session() {
  target="$1"
  [ -n "$target" ] || return 1
  identity_socket="$(control_socket "$(environment_get IBUDO_SOCKET_PATH "$target")" "$2")" || return 1
  identity_app_boot="$(bounded_env "$(environment_get IBUDO_APP_BOOT_ID "$target")")" || return 1
  identity_workspace="$(bounded_env "$(environment_get IBUDO_WORKSPACE_ID "$target")")" || return 1
  identity_workspace_tab="$(bounded_env "$(environment_get IBUDO_WORKSPACE_TAB_ID "$target")")" || return 1
  identity_pane="$(bounded_env "$(environment_get IBUDO_PANE_ID "$target")")" || return 1
  identity_commit
}

identity_from_caller() {
  [ -n "${IBUDO_APP_BOOT_ID+x}" ] || return 1
  [ -n "${IBUDO_WORKSPACE_ID+x}" ] || return 1
  [ -n "${IBUDO_WORKSPACE_TAB_ID+x}" ] || return 1
  [ -n "${IBUDO_PANE_ID+x}" ] || return 1
  identity_socket="$(control_socket "${IBUDO_SOCKET_PATH:-}" "${IBUDO_NAMESPACE:-}")" || return 1
  identity_app_boot="$(bounded_env "${IBUDO_APP_BOOT_ID:-}")" || return 1
  identity_workspace="$(bounded_env "${IBUDO_WORKSPACE_ID:-}")" || return 1
  identity_workspace_tab="$(bounded_env "${IBUDO_WORKSPACE_TAB_ID:-}")" || return 1
  identity_pane="$(bounded_env "${IBUDO_PANE_ID:-}")" || return 1
  identity_commit
}

identity_from_global() {
  identity_socket="$(control_socket "$(environment_get IBUDO_SOCKET_PATH)" "$(environment_get IBUDO_NAMESPACE)")" || return 1
  identity_app_boot="$(bounded_env "$(environment_get IBUDO_APP_BOOT_ID)")" || return 1
  identity_workspace="$(bounded_env "$(environment_get IBUDO_WORKSPACE_ID)")" || return 1
  identity_workspace_tab="$(bounded_env "$(environment_get IBUDO_WORKSPACE_TAB_ID)")" || return 1
  identity_pane="$(bounded_env "$(environment_get IBUDO_PANE_ID)")" || return 1
  identity_commit
}

resolve_identity_bundle() {
  pid="$1"
  fallback="${2:-global}"
  target_session="$3"
  process_namespace="$(process_environment_get "$pid" IBUDO_NAMESPACE || true)"
  identity_from_process "$pid" "$process_namespace" && return 0
  [ -z "$process_namespace" ] || return 1
  [ "$fallback" = "global" ] || return 1
  identity_from_caller && return 0
  [ -z "${IBUDO_NAMESPACE:-}" ] || return 1
  session_namespace="$(environment_get IBUDO_NAMESPACE "$target_session")"
  identity_from_session "$target_session" "$session_namespace" && return 0
  [ -z "$session_namespace" ] || return 1
  identity_from_global && return 0
  return 1
}

identity_inputs_valid() {
  [ -z "${IBUDO_SOCKET_PATH+x}" ] || bounded_env "${IBUDO_SOCKET_PATH:-}" >/dev/null || return 1
  [ -z "${IBUDO_APP_BOOT_ID+x}" ] || bounded_env "${IBUDO_APP_BOOT_ID:-}" >/dev/null || return 1
  [ -z "${IBUDO_WORKSPACE_ID+x}" ] || bounded_env "${IBUDO_WORKSPACE_ID:-}" >/dev/null || return 1
  [ -z "${IBUDO_WORKSPACE_TAB_ID+x}" ] || bounded_env "${IBUDO_WORKSPACE_TAB_ID:-}" >/dev/null || return 1
  [ -z "${IBUDO_PANE_ID+x}" ] || bounded_env "${IBUDO_PANE_ID:-}" >/dev/null || return 1
}

load_marker() {
  value="${IBUDO_TMUX_LOAD_MARKER:-}"
  fallback="$1"
  [ -n "$value" ] || {
    printf '%s' "$fallback"
    return 0
  }
  [ "$(printf '%s' "$value" | wc -c | tr -d ' ')" -le 128 ] || {
    printf '%s' "$fallback"
    return 0
  }
  case "$value" in
    *[!A-Za-z0-9._-]*)
      printf '%s' "$fallback"
      ;;
    *)
      printf '%s' "$value"
      ;;
  esac
}

probe_surface() {
  required_global="client-attached client-active client-session-changed client-detached session-window-changed session-closed window-unlinked"
  required_window="window-pane-changed pane-exited pane-died"
  for hook in $required_global; do
    tmux show-hooks -g "$hook" >/dev/null 2>&1 || return 1
  done
  for hook in $required_window; do
    tmux show-hooks -gw "$hook" >/dev/null 2>&1 || return 1
  done
  for format in socket_path pid; do
    format_available "$format" || return 1
  done
  tmux has-session 2>/dev/null || return 2
  for format in session_id window_id pane_id pane_tty; do
    format_available "$format" || return 1
  done
  client_formats_probeable || return 1
  tmux run-shell -b true >/dev/null 2>&1 || return 1
  tmux run-shell -b -d 0 true >/dev/null 2>&1 || return 1
  lock_probe="ibudo-tmux-probe-$$"
  tmux wait-for -L "$lock_probe" >/dev/null 2>&1 || return 1
  tmux wait-for -U "$lock_probe" >/dev/null 2>&1 || return 1
  base="$(normalized_hook_base "$(option_get "@ibudo-tmux-hook-index-base")")"
  if [ -z "$(hook_entry_line global client-attached "$base")" ]; then
    tmux set-hook -g "client-attached[$base]" 'run-shell -b true' >/dev/null 2>&1 || return 1
    tmux set-hook -gu "client-attached[$base]" >/dev/null 2>&1 || true
  else
    hook_entry_owned global client-attached "$base" || return 1
  fi
}

normalized_hook_base() {
  base="${1:-}"
  case "$base" in
    ''|*[!0-9]*) base=7700 ;;
  esac
  printf '%s' "$base"
}

hook_entry_owned() {
  scope="$1"
  hook="$2"
  index="$3"
  case "$scope" in
    global) output="$(tmux show-hooks -g "$hook" 2>/dev/null || true)" ;;
    window) output="$(tmux show-hooks -gw "$hook" 2>/dev/null || true)" ;;
  esac
  printf '%s\n' "$output" |
    awk -v prefix="$hook[$index]" -v root="$plugin_root/" 'index($0, prefix) == 1 && index($0, root) { found = 1 } END { exit(found ? 0 : 1) }'
}

hook_entry_line() {
  scope="$1"
  hook="$2"
  index="$3"
  case "$scope" in
    global) output="$(tmux show-hooks -g "$hook" 2>/dev/null || true)" ;;
    window) output="$(tmux show-hooks -gw "$hook" 2>/dev/null || true)" ;;
  esac
  printf '%s\n' "$output" |
    awk -v prefix="$hook[$index]" 'index($0, prefix) == 1 { print; exit }'
}

hook_entry_available() {
  line="$(hook_entry_line "$1" "$2" "$3")"
  [ -z "$line" ] && return 0
  printf '%s\n' "$line" |
    awk -v root="$plugin_root/" 'index($0, root) { found = 1 } END { exit(found ? 0 : 1) }'
}

hook_range_available_at_base() {
  base="$(normalized_hook_base "$1")"
  hook_entry_available global session-created "$base" || return 1
  hook_entry_available global client-attached "$base" || return 1
  hook_entry_available global client-active "$((base + 1))" || return 1
  hook_entry_available global client-session-changed "$((base + 2))" || return 1
  hook_entry_available global client-detached "$((base + 3))" || return 1
  hook_entry_available global session-window-changed "$((base + 4))" || return 1
  hook_entry_available global session-closed "$((base + 5))" || return 1
  hook_entry_available global window-unlinked "$((base + 6))" || return 1
  hook_entry_available window window-pane-changed "$((base + 7))" || return 1
  hook_entry_available window pane-exited "$((base + 8))" || return 1
  hook_entry_available window pane-died "$((base + 9))" || return 1
}

unset_plugin_hook() {
  scope="$1"
  hook="$2"
  index="$3"
  hook_entry_owned "$scope" "$hook" "$index" || return 0
  case "$scope" in
    global) tmux set-hook -gu "$hook[$index]" 2>/dev/null || true ;;
    window) tmux set-hook -gwu "$hook[$index]" 2>/dev/null || true ;;
  esac
}

uninstall_hooks_at_base() {
  base="$(normalized_hook_base "$1")"
  unset_plugin_hook global session-created "$base"
  unset_plugin_hook global client-attached "$base"
  unset_plugin_hook global client-active "$((base + 1))"
  unset_plugin_hook global client-session-changed "$((base + 2))"
  unset_plugin_hook global client-detached "$((base + 3))"
  unset_plugin_hook global session-window-changed "$((base + 4))"
  unset_plugin_hook global session-closed "$((base + 5))"
  unset_plugin_hook global window-unlinked "$((base + 6))"
  unset_plugin_hook window window-pane-changed "$((base + 7))"
  unset_plugin_hook window pane-exited "$((base + 8))"
  unset_plugin_hook window pane-died "$((base + 9))"
}

uninstall_hooks() {
  base="$(normalized_hook_base "$(option_get "@ibudo-tmux-hook-index-base")")"
  installed_base="$(option_get "@ibudo-tmux-installed-hook-index-base")"
  [ -n "$installed_base" ] || installed_base=7700
  installed_base="$(normalized_hook_base "$installed_base")"
  uninstall_hooks_at_base "$installed_base"
  [ "$base" = "$installed_base" ] || uninstall_hooks_at_base "$base"
}

cleanup_runtime() {
  acquire_runtime_lock || return 0
  option_unset "@ibudo-tmux-startup-token"
  option_set "@ibudo-tmux-runtime-state" inactive
  if [ -n "${IBUDO_TMUX_RUNTIME_LOCK_READY_FILE:-}" ]; then
    printf '%s\n' "$runtime_lock" >"$IBUDO_TMUX_RUNTIME_LOCK_READY_FILE"
    while [ -e "${IBUDO_TMUX_RUNTIME_LOCK_HOLD_FILE:-}" ]; do sleep 0.01; done
  fi
  uninstall_hooks
  clients="$(option_get "@ibudo-tmux-clients")"
  old_ifs="$IFS"
  IFS=,
  for client_proof in $clients; do
    [ -n "$client_proof" ] || continue
    "$plugin_root/scripts/recovery.sh" cancel "$client_proof" >/dev/null 2>&1 || true
  done
  IFS="$old_ifs"
  owned_options="$(tmux show-options -g 2>/dev/null |
    awk '$1 ~ /^@ibudo-tmux-(client-|pane-|commit-backup-|heartbeat-(active|failures|lease|epoch)-|recovery-(active|lease|epoch|state|next-delay)-)/ { print $1 }')"
  for owned_option in $owned_options; do
    option_unset "$owned_option"
  done
  option_unset "@ibudo-tmux-clients"
  option_unset "@ibudo-tmux-installed-hook-index-base"
  release_runtime_lock
}

activate_runtime() {
  acquire_runtime_lock || return 1
  option_set "@ibudo-tmux-runtime-state" active
  release_runtime_lock
}

defer_load_until_session() {
  base="$(normalized_hook_base "$(option_get "@ibudo-tmux-hook-index-base")")"
  startup_token="$(new_epoch startup)"
  option_set "@ibudo-tmux-startup-token" "$startup_token"
  deferred_load="IBUDO_TMUX_LOAD_MARKER='$(load_marker complete)' '$plugin_root/ibudo.tmux' __startup '$startup_token'"
  tmux set-hook -g "session-created[$base]" "run-shell -b \"$deferred_load\"" 2>/dev/null || return 1
  option_set "@ibudo-tmux-installed-hook-index-base" "$base"
  option_set "@ibudo-tmux-diagnostic" "awaiting-session"
  if tmux has-session 2>/dev/null; then
    tmux run-shell -b "$deferred_load" 2>/dev/null || return 1
  fi
}

install_hooks() {
  base="$(option_get "@ibudo-tmux-hook-index-base")"
  case "$base" in
    ''|*[!0-9]*) base=7700 ;;
  esac
  hook_range_available_at_base "$base" || return 1
  uninstall_hooks
  sync="$plugin_root/scripts/sync.sh"
  heartbeat="$plugin_root/scripts/heartbeat.sh"
  recovery="$plugin_root/scripts/recovery.sh"
  unregister="$plugin_root/scripts/unregister.sh"

  tmux set-hook -g "client-attached[$base]" "run-shell \"$(hook_command "$sync" client queue-register)\""
  tmux set-hook -g "client-active[$((base + 1))]" "run-shell \"$(hook_command "$sync" client queue-update)\""
  tmux set-hook -g "client-session-changed[$((base + 2))]" "run-shell \"$(hook_command "$sync" client queue-update)\""
  tmux set-hook -g "client-detached[$((base + 3))]" "run-shell \"$(hook_command "$unregister" client queue)\""
  tmux set-hook -g "session-window-changed[$((base + 4))]" "run-shell \"$(hook_command "$sync" window queue-update)\""
  tmux set-hook -g "session-closed[$((base + 5))]" "run-shell \"$(hook_command "$unregister" session queue)\""
  tmux set-hook -g "window-unlinked[$((base + 6))]" "run-shell \"$(hook_command "$unregister" window queue)\""
  tmux set-hook -gw "window-pane-changed[$((base + 7))]" "run-shell \"$(hook_command "$sync" pane queue-update)\""
  tmux set-hook -gw "pane-exited[$((base + 8))]" "run-shell \"$(hook_command "$unregister" pane queue)\""
  tmux set-hook -gw "pane-died[$((base + 9))]" "run-shell \"$(hook_command "$unregister" pane queue)\""

  option_set "@ibudo-tmux-installed-hook-index-base" "$base"
}

retained_client_eligible() {
  client_proof="$1"
  [ "$(option_get "@ibudo-tmux-client-$client_proof-primary")" = "$client_proof" ] || return 1
  stored_socket="$(option_get "@ibudo-tmux-client-$client_proof-tmux-socket")"
  stored_pid="$(option_get "@ibudo-tmux-client-$client_proof-tmux-pid")"
  stored_name="$(option_get "@ibudo-tmux-client-$client_proof-name")"
  stored_tty="$(option_get "@ibudo-tmux-client-$client_proof-tty")"
  [ -n "$stored_socket" ] && [ -n "$stored_pid" ] && [ -n "$stored_name" ] && [ -n "$stored_tty" ] || return 1
  [ "$stored_socket" = "$(tmux_get '#{socket_path}')" ] || return 1
  [ "$stored_pid" = "$(tmux_get '#{pid}')" ] || return 1
  tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}|#{client_tty}|#{client_session}|#{client_pid}' 2>/dev/null |
    awk -F'|' -v name="$stored_name" -v tty="$stored_tty" '
      $1 == name && $2 == tty && $3 != "" && $4 ~ /^[0-9]+$/ { matches += 1 }
      END { exit(matches == 1 ? 0 : 1) }
    '
}

resume_retained_clients() {
  heartbeat="$plugin_root/scripts/heartbeat.sh"
  recovery="$plugin_root/scripts/recovery.sh"
  unregister="$plugin_root/scripts/unregister.sh"

  clients="$(option_get "@ibudo-tmux-clients")"
  old_ifs="$IFS"
  IFS=,
  for client_proof in $clients; do
    [ -n "$client_proof" ] || continue
    retained_epoch="$(option_get "@ibudo-tmux-client-$client_proof-epoch")"
    if ! retained_client_eligible "$client_proof"; then
      [ -n "$retained_epoch" ] && "$unregister" run "$client_proof" "$retained_epoch" >/dev/null 2>&1 || true
      continue
    fi
    recovery_state="$(option_get "@ibudo-tmux-recovery-state-$client_proof")"
    case "$recovery_state" in
      discovering|suspended) "$recovery" wake "$client_proof" "$retained_epoch" >/dev/null 2>&1 || true ;;
      *) "$heartbeat" schedule "$client_proof" "$retained_epoch" >/dev/null 2>&1 || true ;;
    esac
  done
  IFS="$old_ifs"
}

append_client() {
  client_proof="$1"
  clients="$(option_get "@ibudo-tmux-clients")"
  case ",$clients," in
    *",$client_proof,"*) ;;
    ,,) option_set "@ibudo-tmux-clients" "$client_proof" ;;
    *) option_set "@ibudo-tmux-clients" "$clients,$client_proof" ;;
  esac
}

store_client_mapping() {
  proof="$1"
  primary="$2"
  option_set "@ibudo-tmux-client-$proof-socket" "$ibudo_socket"
  option_set "@ibudo-tmux-client-$proof-app-boot" "$app_boot_id"
  option_set "@ibudo-tmux-client-$proof-workspace" "$workspace_id"
  option_set "@ibudo-tmux-client-$proof-workspace-tab" "$workspace_tab_id"
  option_set "@ibudo-tmux-client-$proof-pane" "$ibudo_pane_id"
  option_set "@ibudo-tmux-client-$proof-name" "$client_name"
  option_set "@ibudo-tmux-client-$proof-tty" "$client_tty"
  option_set "@ibudo-tmux-client-$proof-pane-tty" "$pane_tty"
  option_set "@ibudo-tmux-client-$proof-tmux-socket" "$socket_path"
  option_set "@ibudo-tmux-client-$proof-tmux-pid" "$server_pid"
  option_set "@ibudo-tmux-client-$proof-session" "$session_id"
  option_set "@ibudo-tmux-client-$proof-window" "$window_id"
  option_set "@ibudo-tmux-client-$proof-tmux-pane" "$pane_id"
  option_set "@ibudo-tmux-client-$proof-primary" "$primary"
}

client_record() {
  target="$1"
  [ -n "$target" ] || return 1
  tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}|#{client_tty}|#{client_session}|#{client_pid}' 2>/dev/null |
    awk -F'|' -v target="$target" '$1 == target { print; exit }'
}

seed_client_mapping() {
  IBUDO_TMUX_SEEDED_CLIENT_PROOF=""
  client_target="${1:-}"
  identity_fallback="${2:-global}"
  socket_path="$(first_bounded "${IBUDO_TMUX_SOCKET_PATH:-}" || true)"
  [ -n "$socket_path" ] || socket_path="$(tmux_get '#{socket_path}')"
  server_pid="$(first_bounded "${IBUDO_TMUX_SERVER_PID:-}" || true)"
  [ -n "$server_pid" ] || server_pid="$(tmux_get '#{pid}')"
  if [ -n "$client_target" ]; then
    case "$client_target" in
      record:*)
        record="${client_target#record:}"
        client_name="$(printf '%s\n' "$record" | awk -F'|' '{ print $1 }')"
        client_tty="$(printf '%s\n' "$record" | awk -F'|' '{ print $2 }')"
        client_session_name="$(printf '%s\n' "$record" | awk -F'|' '{ print $3 }')"
        client_pid="$(printf '%s\n' "$record" | awk -F'|' '{ print $4 }')"
        if [ -n "$client_session_name" ]; then
          session_id="$(tmux_server display-message -p -t "$client_session_name:" '#{session_id}' 2>/dev/null || true)"
          window_id="$(tmux_server display-message -p -t "$client_session_name:" '#{window_id}' 2>/dev/null || true)"
          pane_id="$(tmux_server display-message -p -t "$client_session_name:" '#{pane_id}' 2>/dev/null || true)"
          pane_tty="$(tmux_server display-message -p -t "$client_session_name:" '#{pane_tty}' 2>/dev/null || true)"
        else
          session_id=""
          window_id=""
          pane_id=""
          pane_tty=""
        fi
        ;;
      *)
        record="$(client_record "$client_target" || true)"
        if [ -n "$record" ]; then
          client_name="$(printf '%s\n' "$record" | awk -F'|' '{ print $1 }')"
          client_tty="$(printf '%s\n' "$record" | awk -F'|' '{ print $2 }')"
          client_session_name="$(printf '%s\n' "$record" | awk -F'|' '{ print $3 }')"
          client_pid="$(printf '%s\n' "$record" | awk -F'|' '{ print $4 }')"
          if [ -n "$client_session_name" ]; then
            session_id="$(tmux_server display-message -p -t "$client_session_name:" '#{session_id}' 2>/dev/null || true)"
            window_id="$(tmux_server display-message -p -t "$client_session_name:" '#{window_id}' 2>/dev/null || true)"
            pane_id="$(tmux_server display-message -p -t "$client_session_name:" '#{pane_id}' 2>/dev/null || true)"
            pane_tty="$(tmux_server display-message -p -t "$client_session_name:" '#{pane_tty}' 2>/dev/null || true)"
          else
            session_id=""
            window_id=""
            pane_id=""
            pane_tty=""
          fi
        else
          client_name="$(tmux display-message -p -c "$client_target" '#{client_name}' 2>/dev/null || true)"
          client_tty="$(tmux display-message -p -c "$client_target" '#{client_tty}' 2>/dev/null || true)"
          session_id="$(tmux display-message -p -c "$client_target" '#{session_id}' 2>/dev/null || true)"
          window_id="$(tmux display-message -p -c "$client_target" '#{window_id}' 2>/dev/null || true)"
          pane_id="$(tmux display-message -p -c "$client_target" '#{pane_id}' 2>/dev/null || true)"
          pane_tty="$(tmux display-message -p -c "$client_target" '#{pane_tty}' 2>/dev/null || true)"
          client_pid="$(tmux display-message -p -c "$client_target" '#{client_pid}' 2>/dev/null || true)"
        fi
        ;;
    esac
  else
    client_name="$(first_bounded "${IBUDO_TMUX_CLIENT_NAME:-}" "${IBUDO_TMUX_HOOK_CLIENT:-}" || true)"
    [ -n "$client_name" ] || client_name="$(tmux_get '#{client_name}')"
    [ -n "$client_name" ] || client_name="$(tmux_get '#{hook_client}')"
    client_tty="$(first_bounded "${IBUDO_TMUX_CLIENT_TTY:-}" || true)"
    [ -n "$client_tty" ] || client_tty="$(tmux_get '#{client_tty}')"
    [ -n "$client_tty" ] || client_tty="${TTY:-}"
    [ -n "$client_tty" ] || client_tty="$(tty 2>/dev/null || true)"
    session_id="$(first_bounded "${IBUDO_TMUX_SESSION_ID:-}" "${IBUDO_TMUX_HOOK_SESSION:-}" || true)"
    [ -n "$session_id" ] || session_id="$(tmux_get '#{session_id}')"
    window_id="$(first_bounded "${IBUDO_TMUX_WINDOW_ID:-}" "${IBUDO_TMUX_HOOK_WINDOW:-}" || true)"
    [ -n "$window_id" ] || window_id="$(tmux_get '#{window_id}')"
    pane_id="$(first_bounded "${IBUDO_TMUX_PANE_ID:-}" "${IBUDO_TMUX_HOOK_PANE:-}" || true)"
    [ -n "$pane_id" ] || pane_id="$(tmux_get '#{pane_id}')"
    pane_tty="$(first_bounded "${IBUDO_TMUX_PANE_TTY:-}" || true)"
    [ -n "$pane_tty" ] || pane_tty="$(tmux_get '#{pane_tty}')"
    client_pid="$(first_bounded "${IBUDO_TMUX_CLIENT_PID:-}" || true)"
  fi
  [ "$(tmux display-message -p -c "$client_name" '#{client_control_mode}' 2>/dev/null || true)" != 1 ] || return 0
  resolve_identity_bundle "$client_pid" "$identity_fallback" "$session_id" || return 0
  [ -n "$ibudo_socket" ] || return 0
  [ -n "$app_boot_id" ] || return 0
  [ -n "$workspace_id" ] || return 0
  [ -n "$workspace_tab_id" ] || return 0
  [ -n "$ibudo_pane_id" ] || return 0

  [ -n "$client_name" ] || client_name="$client_tty"
  [ -n "$client_name" ] || return 0
  [ -n "$socket_path" ] || return 0
  [ -n "$server_pid" ] || return 0
  [ -n "$session_id" ] || return 0
  [ -n "$window_id" ] || return 0
  [ -n "$pane_id" ] || return 0
  [ -n "$pane_tty" ] || return 0

  client_proof="$(hash_value "$socket_path|$server_pid|client:$client_name")"
  tty_proof=""
  [ -n "$client_tty" ] && tty_proof="$(hash_value "$socket_path|$server_pid|tty:$client_tty")"
  pane_proof="$(hash_value "$socket_path|$server_pid|pane:$pane_id")"

  acquire_mapping_lock "$client_proof" || return 0
  seed_mapping_lock="$client_proof"
  acquire_runtime_lock || {
    release_mapping_lock
    seed_mapping_lock=""
    return 0
  }
  if [ "$(option_get "@ibudo-tmux-runtime-state")" = inactive ] ||
    [ "$(option_get "@ibudo-tmux-enabled")" != on ]; then
    release_runtime_lock
    release_mapping_lock
    seed_mapping_lock=""
    return 0
  fi
  hold_acquired_lock "$client_proof"
  binding_epoch="$(new_epoch "$client_proof")"
  option_unset "@ibudo-tmux-client-$client_proof-epoch"
  option_unset "@ibudo-tmux-client-$client_proof-registered-epoch"
  [ -n "$tty_proof" ] && option_unset "@ibudo-tmux-client-$tty_proof-epoch"
  option_unset "@ibudo-tmux-client-$pane_proof-epoch"

  store_client_mapping "$client_proof" "$client_proof"
  [ -n "$tty_proof" ] && store_client_mapping "$tty_proof" "$client_proof"
  store_client_mapping "$pane_proof" "$client_proof"
  option_set "@ibudo-tmux-pane-$pane_proof-client" "$client_proof"
  [ -n "$tty_proof" ] && option_set "@ibudo-tmux-client-$tty_proof-epoch" "$binding_epoch"
  option_set "@ibudo-tmux-client-$pane_proof-epoch" "$binding_epoch"
  append_client "$client_proof"
  option_set "@ibudo-tmux-client-$client_proof-epoch" "$binding_epoch"
  release_runtime_lock
  release_mapping_lock
  seed_mapping_lock=""
  IBUDO_TMUX_SEEDED_CLIENT_PROOF="$client_proof"
}

register_seeded_client() {
  [ -n "${IBUDO_TMUX_SEEDED_CLIENT_PROOF:-}" ] || return 0
  seeded_proof="$IBUDO_TMUX_SEEDED_CLIENT_PROOF"
  seeded_socket_path="$(option_get "@ibudo-tmux-client-$seeded_proof-tmux-socket")"
  seeded_server_pid="$(option_get "@ibudo-tmux-client-$seeded_proof-tmux-pid")"
  seeded_client_name="$(option_get "@ibudo-tmux-client-$seeded_proof-name")"
  seeded_client_tty="$(option_get "@ibudo-tmux-client-$seeded_proof-tty")"
  seeded_session_id="$(option_get "@ibudo-tmux-client-$seeded_proof-session")"
  seeded_window_id="$(option_get "@ibudo-tmux-client-$seeded_proof-window")"
  seeded_pane_id="$(option_get "@ibudo-tmux-client-$seeded_proof-tmux-pane")"
  seeded_pane_tty="$(option_get "@ibudo-tmux-client-$seeded_proof-pane-tty")"
  [ -n "$seeded_socket_path" ] || return 0
  [ -n "$seeded_server_pid" ] || return 0
  [ -n "$seeded_client_name" ] || return 0
  [ -n "$seeded_client_tty" ] || return 0
  [ -n "$seeded_session_id" ] || return 0
  [ -n "$seeded_window_id" ] || return 0
  [ -n "$seeded_pane_id" ] || return 0
  [ -n "$seeded_pane_tty" ] || return 0
  IBUDO_TMUX_CLIENT_PROOF="$seeded_proof" \
  IBUDO_TMUX_HOOK_SCOPE=client \
  IBUDO_TMUX_HOOK_CLIENT="$seeded_client_name" \
  IBUDO_TMUX_HOOK_SESSION="$seeded_session_id" \
  IBUDO_TMUX_HOOK_WINDOW="$seeded_window_id" \
  IBUDO_TMUX_HOOK_PANE="$seeded_pane_id" \
  IBUDO_TMUX_SOCKET_PATH="$seeded_socket_path" \
  IBUDO_TMUX_SERVER_PID="$seeded_server_pid" \
  IBUDO_TMUX_CLIENT_NAME="$seeded_client_name" \
  IBUDO_TMUX_CLIENT_TTY="$seeded_client_tty" \
  IBUDO_TMUX_SESSION_ID="$seeded_session_id" \
  IBUDO_TMUX_WINDOW_ID="$seeded_window_id" \
  IBUDO_TMUX_PANE_ID="$seeded_pane_id" \
  IBUDO_TMUX_PANE_TTY="$seeded_pane_tty" \
  "$plugin_root/scripts/sync.sh" register >/dev/null 2>&1 || true
}

attached_client_targets() {
  tmux_server list-clients -f '#{==:#{client_control_mode},0}' -F 'record:#{client_name}|#{client_tty}|#{client_session}|#{client_pid}' 2>/dev/null |
    awk -F'|' 'NF && !seen[$1]++ { print }'
}

auto_bootstrap_attached_clients() {
  socket_path="$(tmux_get '#{socket_path}')"
  client_targets="$(attached_client_targets)"
  client_count="$(printf '%s\n' "$client_targets" | awk 'NF { count += 1 } END { print count + 0 }')"
  seeded_count=0
  old_ifs="$IFS"
  IFS='
'
  for client_target in $client_targets; do
    [ -n "$client_target" ] || continue
    seed_client_mapping "$client_target" process
    if [ -n "${IBUDO_TMUX_SEEDED_CLIENT_PROOF:-}" ]; then
      seeded_count=$((seeded_count + 1))
      register_seeded_client
    fi
  done
  if [ "$seeded_count" -eq 0 ] && [ "$client_count" -eq 1 ]; then
    for client_target in $client_targets; do
      [ -n "$client_target" ] || continue
      seed_client_mapping "$client_target" global
      register_seeded_client
    done
  fi
  IFS="$old_ifs"
}

bootstrap() {
  enabled="$(option_get "@ibudo-tmux-enabled")"
  [ -n "$enabled" ] || enabled="on"
  [ "$enabled" = "on" ] || exit 0
  identity_inputs_valid || exit 0
  base="$(normalized_hook_base "$(option_get "@ibudo-tmux-hook-index-base")")"
  if ! hook_range_available_at_base "$base"; then
    option_set "@ibudo-tmux-diagnostic" "hook-index-conflict"
    exit 0
  fi
  if ! probe_surface; then
    cleanup_runtime
    option_set "@ibudo-tmux-diagnostic" "unsupported-tmux-surface"
    exit 0
  fi
  activate_runtime || exit 0
  seed_client_mapping
  register_seeded_client
}

case "${1:-load}" in
  bootstrap|__seed) ;;
  *)
    acquire_startup_lock || exit 0
    if [ "${1:-load}" = __startup ]; then
      [ -n "${2:-}" ] && [ "$(option_get "@ibudo-tmux-startup-token")" = "$2" ] || exit 0
    fi
    option_unset "@ibudo-tmux-startup-token"
    ;;
esac

case "${1:-load}" in
  bootstrap)
    option_default "@ibudo-tmux-enabled" "on"
    option_default "@ibudo-tmux-heartbeat-seconds" "10"
    option_default "@ibudo-tmux-recovery-seconds" "5"
    option_default "@ibudo-tmux-hook-index-base" "7700"
    option_default "@ibudo-tmux-helper" "$plugin_root/bin/ibudo-tmux"
    include_ibudo_update_environment
    bootstrap
    ;;
  __seed)
    seed_client_mapping "${2:-}" "${3:-global}"
    ;;
  unload)
    cleanup_runtime
    option_set "@ibudo-tmux-diagnostic" "unloaded"
    option_set "@ibudo-tmux-load-complete" "$(load_marker unloaded)"
    ;;
  load|*)
    option_default "@ibudo-tmux-enabled" "on"
    option_default "@ibudo-tmux-heartbeat-seconds" "10"
    option_default "@ibudo-tmux-recovery-seconds" "5"
    option_default "@ibudo-tmux-hook-index-base" "7700"
    option_default "@ibudo-tmux-helper" "$plugin_root/bin/ibudo-tmux"
    enabled="$(option_get "@ibudo-tmux-enabled")"
    [ -n "$enabled" ] || enabled="on"
    if [ "$enabled" != "on" ]; then
      acquire_runtime_lock || exit 0
      option_set "@ibudo-tmux-runtime-state" inactive
      release_runtime_lock
      uninstall_hooks
      clients="$(option_get "@ibudo-tmux-clients")"
      old_ifs="$IFS"
      IFS=,
      for client_proof in $clients; do
        [ -n "$client_proof" ] || continue
        "$plugin_root/scripts/recovery.sh" cancel "$client_proof" >/dev/null 2>&1 || true
        option_set "@ibudo-tmux-heartbeat-active-$client_proof" off
        option_unset "@ibudo-tmux-heartbeat-lease-$client_proof"
        option_unset "@ibudo-tmux-heartbeat-epoch-$client_proof"
      done
      IFS="$old_ifs"
      option_unset "@ibudo-tmux-installed-hook-index-base"
      option_set "@ibudo-tmux-diagnostic" "disabled"
      option_set "@ibudo-tmux-load-complete" "$(load_marker disabled)"
      exit 0
    fi
    include_ibudo_update_environment
    base="$(normalized_hook_base "$(option_get "@ibudo-tmux-hook-index-base")")"
    if ! hook_range_available_at_base "$base"; then
      option_set "@ibudo-tmux-diagnostic" "hook-index-conflict"
      option_set "@ibudo-tmux-load-complete" "$(load_marker conflict)"
      exit 0
    fi
    if probe_surface; then
      activate_runtime || exit 0
      if install_hooks; then
        remote_clients >/dev/null 2>&1 || true
        auto_bootstrap_attached_clients
        resume_retained_clients
        option_set "@ibudo-tmux-diagnostic" "supported"
        option_set "@ibudo-tmux-load-complete" "$(load_marker complete)"
      else
        option_set "@ibudo-tmux-diagnostic" "hook-index-conflict"
        option_set "@ibudo-tmux-load-complete" "$(load_marker conflict)"
        exit 0
      fi
    else
      probe_status=$?
      if [ "$probe_status" = 2 ] && defer_load_until_session; then
        exit 0
      fi
      cleanup_runtime
      option_set "@ibudo-tmux-diagnostic" "unsupported-tmux-surface"
      option_set "@ibudo-tmux-load-complete" "$(load_marker unsupported)"
      exit 0
    fi
    ;;
esac

exit 0
