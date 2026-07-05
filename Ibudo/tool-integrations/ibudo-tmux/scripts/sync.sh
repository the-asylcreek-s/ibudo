#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
action="${1:-update}"

tmux_get() {
  tmux display-message -p "$1" 2>/dev/null || true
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

hash_value() {
  printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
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

mapped_proof() {
  proof="$1"
  [ -n "$proof" ] || return 1
  [ -n "$(option_get "@ibudo-tmux-client-$proof-socket")" ] || return 1
  primary="$(option_get "@ibudo-tmux-client-$proof-primary")"
  [ -n "$primary" ] && proof="$primary"
  printf '%s' "$proof"
}

mapped_pane_proof() {
  target_pane="$1"
  [ -n "$target_pane" ] || return 1
  [ -n "$socket_path" ] || return 1
  [ -n "$server_pid" ] || return 1
  target_pane_proof="$(hash_value "$socket_path|$server_pid|pane:$target_pane")"
  mapped_proof "$(option_get "@ibudo-tmux-pane-$target_pane_proof-client")" && return 0
  mapped_proof "$target_pane_proof" && return 0
  return 1
}

mapped_client_or_tty_proof() {
  target_client="$1"
  [ -n "$target_client" ] || return 1
  mapped_proof "$(hash_value "$socket_path|$server_pid|client:$target_client")" && return 0
  mapped_proof "$(hash_value "$socket_path|$server_pid|tty:$target_client")" && return 0
  return 1
}

mapped_client_name_proof() {
  target_client="$1"
  [ -n "$target_client" ] || return 1
  mapped_proof "$(hash_value "$socket_path|$server_pid|client:$target_client")"
}

mapped_client_tty_proof() {
  target_tty="$1"
  [ -n "$target_tty" ] || return 1
  mapped_proof "$(hash_value "$socket_path|$server_pid|tty:$target_tty")"
}

mapped_hook_client_proof() {
  [ -n "$hook_client" ] && {
    mapped_client_or_tty_proof "$hook_client" && return 0
  }
  [ -n "$client_name" ] && {
    mapped_client_name_proof "$client_name" && return 0
  }
  [ -n "$client_tty" ] && {
    mapped_client_tty_proof "$client_tty" && return 0
  }
  return 1
}

mapped_target_pane_proof() {
  [ -n "$hook_pane_id" ] && {
    mapped_pane_proof "$hook_pane_id" && return 0
  }
  [ -n "$pane_id" ] && {
    mapped_pane_proof "$pane_id" && return 0
  }
  return 1
}

mapped_target_window_proof() {
  mapped_stored_target_proof window "$hook_window_id" && return 0
  mapped_stored_target_proof window "$window_id" && return 0
  return 1
}

mapped_target_session_proof() {
  mapped_stored_target_proof session "$hook_session_id" && return 0
  mapped_stored_target_proof session "$session_id" && return 0
  return 1
}

mapped_stored_target_proof() {
  suffix="$1"
  target_value="$2"
  [ -n "$target_value" ] || return 1
  matches="$(tmux show-options -g 2>/dev/null |
    awk -v suffix="$suffix" -v target="$target_value" '
      $1 ~ /^@ibudo-tmux-client-/ && $1 ~ ("-" suffix "$") && $2 == target {
        key = $1
        sub(/^@ibudo-tmux-client-/, "", key)
        sub("-" suffix "$", "", key)
        print key
      }
    ')"
  for proof in $matches; do
    mapped_proof "$proof" && return 0
  done
  return 1
}

resolve_client_proof() {
  [ -n "${IBUDO_TMUX_CLIENT_PROOF:-}" ] && {
    mapped_proof "$IBUDO_TMUX_CLIENT_PROOF" && return 0
  }
  case "$hook_scope" in
    client)
      mapped_hook_client_proof && return 0
      ;;
    pane)
      mapped_hook_client_proof && return 0
      mapped_target_pane_proof && return 0
      mapped_target_window_proof && return 0
      mapped_target_session_proof && return 0
      ;;
    window)
      mapped_hook_client_proof && return 0
      mapped_target_window_proof && return 0
      mapped_target_pane_proof && return 0
      mapped_target_session_proof && return 0
      ;;
    session)
      mapped_hook_client_proof && return 0
      mapped_target_session_proof && return 0
      mapped_target_window_proof && return 0
      mapped_target_pane_proof && return 0
      ;;
    *)
      mapped_hook_client_proof && return 0
      mapped_target_pane_proof && return 0
      mapped_target_window_proof && return 0
      mapped_target_session_proof && return 0
      ;;
  esac
  return 1
}

try_auto_bootstrap_seed() {
  case "$action" in
    register|update) ;;
    *) return 1 ;;
  esac
  client_count="$(tmux list-clients -F '#{client_name}' 2>/dev/null | awk 'NF { count += 1 } END { print count + 0 }')"
  identity_fallback=process
  [ "$client_count" -eq 1 ] && identity_fallback=global
  seed_client_target=""
  if [ "$hook_scope" = "client" ]; then
    seed_client_target="$(first_bounded "$client_name" "$hook_client" || true)"
  fi
  (
    unset IBUDO_TMUX_CLIENT_PROOF
    IBUDO_TMUX_HOOK_SCOPE="$hook_scope"
    IBUDO_TMUX_HOOK_CLIENT="$hook_client"
    IBUDO_TMUX_HOOK_SESSION="$hook_session_id"
    IBUDO_TMUX_HOOK_WINDOW="$hook_window_id"
    IBUDO_TMUX_HOOK_PANE="$hook_pane_id"
    IBUDO_TMUX_SOCKET_PATH="$socket_path"
    IBUDO_TMUX_SERVER_PID="$server_pid"
    IBUDO_TMUX_CLIENT_NAME="$client_name"
    IBUDO_TMUX_CLIENT_TTY="$client_tty"
    IBUDO_TMUX_CLIENT_PID="${IBUDO_TMUX_CLIENT_PID:-}"
    IBUDO_TMUX_SESSION_ID="$session_id"
    IBUDO_TMUX_WINDOW_ID="$window_id"
    IBUDO_TMUX_PANE_ID="$pane_id"
    IBUDO_TMUX_PANE_TTY="$pane_tty"
    export IBUDO_TMUX_HOOK_SCOPE IBUDO_TMUX_HOOK_CLIENT IBUDO_TMUX_HOOK_SESSION
    export IBUDO_TMUX_HOOK_WINDOW IBUDO_TMUX_HOOK_PANE IBUDO_TMUX_SOCKET_PATH
    export IBUDO_TMUX_SERVER_PID IBUDO_TMUX_CLIENT_NAME IBUDO_TMUX_CLIENT_TTY
    export IBUDO_TMUX_CLIENT_PID IBUDO_TMUX_SESSION_ID IBUDO_TMUX_WINDOW_ID
    export IBUDO_TMUX_PANE_ID IBUDO_TMUX_PANE_TTY
    "$plugin_root/ibudo.tmux" __seed "$seed_client_target" "$identity_fallback" >/dev/null 2>&1
  )
}

store_mapping_for_proof() {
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

unset_mapping_for_proof() {
  proof="$1"
  [ -n "$proof" ] || return 0
  [ "$proof" != "$client_proof" ] || return 0
  [ "$(option_get "@ibudo-tmux-client-$proof-primary")" = "$client_proof" ] || return 0
  for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary; do
    option_unset "@ibudo-tmux-client-$proof-$suffix"
  done
}

refresh_client_mapping() {
  current_tty_proof=""
  current_pane_proof=""
  previous_tty_proof=""
  previous_pane_proof=""
  [ -n "$client_tty" ] && current_tty_proof="$(hash_value "$socket_path|$server_pid|tty:$client_tty")"
  [ -n "$pane_id" ] && current_pane_proof="$(hash_value "$socket_path|$server_pid|pane:$pane_id")"
  [ -n "$stored_client_tty" ] && previous_tty_proof="$(hash_value "$stored_socket_path|$stored_server_pid|tty:$stored_client_tty")"
  [ -n "$stored_pane_id" ] && previous_pane_proof="$(hash_value "$stored_socket_path|$stored_server_pid|pane:$stored_pane_id")"

  [ "$previous_tty_proof" = "$current_tty_proof" ] || unset_mapping_for_proof "$previous_tty_proof"
  if [ "$previous_pane_proof" != "$current_pane_proof" ]; then
    [ -n "$previous_pane_proof" ] && option_unset "@ibudo-tmux-pane-$previous_pane_proof-client"
    unset_mapping_for_proof "$previous_pane_proof"
  fi

  store_mapping_for_proof "$client_proof" "$client_proof"
  [ -n "$current_tty_proof" ] && store_mapping_for_proof "$current_tty_proof" "$client_proof"
  if [ -n "$current_pane_proof" ]; then
    store_mapping_for_proof "$current_pane_proof" "$client_proof"
    option_set "@ibudo-tmux-pane-$current_pane_proof-client" "$client_proof"
  fi
}

enabled="$(option_get "@ibudo-tmux-enabled")"
[ "$enabled" = "on" ] || exit 0

hook_client="$(first_bounded "${IBUDO_TMUX_HOOK_CLIENT:-}" || true)"
hook_scope="$(first_bounded "${IBUDO_TMUX_HOOK_SCOPE:-}" || true)"
case "$hook_scope" in
  client|pane|window|session|'') ;;
  *) hook_scope="" ;;
esac
hook_session_id="$(first_bounded "${IBUDO_TMUX_HOOK_SESSION:-}" || true)"
hook_window_id="$(first_bounded "${IBUDO_TMUX_HOOK_WINDOW:-}" || true)"
hook_pane_id="$(first_bounded "${IBUDO_TMUX_HOOK_PANE:-}" || true)"
socket_path="$(first_bounded "${IBUDO_TMUX_SOCKET_PATH:-}" || true)"
[ -n "$socket_path" ] || socket_path="$(tmux_get '#{socket_path}')"
server_pid="$(first_bounded "${IBUDO_TMUX_SERVER_PID:-}" || true)"
[ -n "$server_pid" ] || server_pid="$(tmux_get '#{pid}')"
client_name="$(first_bounded "$hook_client" "${IBUDO_TMUX_CLIENT_NAME:-}" || true)"
[ -n "$client_name" ] || client_name="$(tmux_get '#{client_name}')"
[ -n "$client_name" ] || client_name="$(tmux_get '#{hook_client}')"
client_tty="$(first_bounded "${IBUDO_TMUX_CLIENT_TTY:-}" || true)"
[ -n "$client_tty" ] || client_tty="$(tmux_get '#{client_tty}')"
session_id="$(first_bounded "$hook_session_id" "${IBUDO_TMUX_SESSION_ID:-}" || true)"
[ -n "$session_id" ] || session_id="$(tmux_get '#{session_id}')"
window_id="$(first_bounded "$hook_window_id" "${IBUDO_TMUX_WINDOW_ID:-}" || true)"
[ -n "$window_id" ] || window_id="$(tmux_get '#{window_id}')"
pane_id="$(first_bounded "$hook_pane_id" "${IBUDO_TMUX_PANE_ID:-}" || true)"
[ -n "$pane_id" ] || pane_id="$(tmux_get '#{pane_id}')"
pane_tty="$(first_bounded "${IBUDO_TMUX_PANE_TTY:-}" || true)"
[ -n "$pane_tty" ] || pane_tty="$(tmux_get '#{pane_tty}')"
client_proof="$(resolve_client_proof)" || {
  try_auto_bootstrap_seed || exit 0
  client_proof="$(resolve_client_proof)" || exit 0
}

ibudo_socket="$(option_get "@ibudo-tmux-client-$client_proof-socket")"
app_boot_id="$(option_get "@ibudo-tmux-client-$client_proof-app-boot")"
workspace_id="$(option_get "@ibudo-tmux-client-$client_proof-workspace")"
workspace_tab_id="$(option_get "@ibudo-tmux-client-$client_proof-workspace-tab")"
ibudo_pane_id="$(option_get "@ibudo-tmux-client-$client_proof-pane")"
stored_client_name="$(option_get "@ibudo-tmux-client-$client_proof-name")"
stored_client_tty="$(option_get "@ibudo-tmux-client-$client_proof-tty")"
stored_socket_path="$(option_get "@ibudo-tmux-client-$client_proof-tmux-socket")"
stored_server_pid="$(option_get "@ibudo-tmux-client-$client_proof-tmux-pid")"
stored_session_id="$(option_get "@ibudo-tmux-client-$client_proof-session")"
stored_window_id="$(option_get "@ibudo-tmux-client-$client_proof-window")"
stored_pane_id="$(option_get "@ibudo-tmux-client-$client_proof-tmux-pane")"
stored_pane_tty="$(option_get "@ibudo-tmux-client-$client_proof-pane-tty")"
if [ "$action" = "unregister" ]; then
  client_name="$stored_client_name"
  client_tty="$stored_client_tty"
  socket_path="$stored_socket_path"
  server_pid="$stored_server_pid"
  session_id="$stored_session_id"
  window_id="$stored_window_id"
  pane_id="$stored_pane_id"
  pane_tty="$stored_pane_tty"
else
  [ -n "$client_name" ] || client_name="$stored_client_name"
  [ -n "$client_tty" ] || client_tty="$stored_client_tty"
  [ -n "$socket_path" ] || socket_path="$stored_socket_path"
  [ -n "$server_pid" ] || server_pid="$stored_server_pid"
  [ -n "$session_id" ] || session_id="$stored_session_id"
  [ -n "$window_id" ] || window_id="$stored_window_id"
  [ -n "$pane_id" ] || pane_id="$stored_pane_id"
  [ -n "$pane_tty" ] || pane_tty="$stored_pane_tty"
fi

[ -n "$ibudo_socket" ] || exit 0
[ -n "$app_boot_id" ] || exit 0
[ -n "$workspace_id" ] || exit 0
[ -n "$workspace_tab_id" ] || exit 0
[ -n "$ibudo_pane_id" ] || exit 0

if [ "$action" != "unregister" ]; then
  [ -n "$client_name" ] || exit 0
  [ -n "$socket_path" ] || exit 0
  [ -n "$server_pid" ] || exit 0
  [ -n "$session_id" ] || exit 0
  [ -n "$window_id" ] || exit 0
  [ -n "$pane_id" ] || exit 0
  [ -n "$client_tty" ] || exit 0
  [ -n "$pane_tty" ] || exit 0
fi

status_file="${TMPDIR:-/tmp}/ibudo-tmux-sync-$$.status"
IBUDO_SOCKET_PATH="$ibudo_socket" \
IBUDO_APP_BOOT_ID="$app_boot_id" \
IBUDO_WORKSPACE_ID="$workspace_id" \
IBUDO_WORKSPACE_TAB_ID="$workspace_tab_id" \
IBUDO_PANE_ID="$ibudo_pane_id" \
IBUDO_TMUX_SOCKET_PATH="$socket_path" \
IBUDO_TMUX_SERVER_PID="$server_pid" \
IBUDO_TMUX_SESSION_ID="$session_id" \
IBUDO_TMUX_WINDOW_ID="$window_id" \
IBUDO_TMUX_PANE_ID="$pane_id" \
IBUDO_TMUX_CLIENT_NAME="$client_name" \
IBUDO_TMUX_CLIENT_TTY="$client_tty" \
IBUDO_TMUX_PANE_TTY="$pane_tty" \
IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
IBUDO_TMUX_INSTANCE_ID= \
IBUDO_TMUX_STATUS_FILE="$status_file" \
"$(option_get "@ibudo-tmux-helper")" "$action" >/dev/null 2>&1 || true

status="$(cat "$status_file" 2>/dev/null || true)"
rm -f "$status_file"
if [ "$status" = "ok" ]; then
  [ "$action" = "unregister" ] && exit 0
  refresh_client_mapping
  option_set "@ibudo-tmux-heartbeat-failures-$client_proof" "0"
  option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"
  "$plugin_root/scripts/heartbeat.sh" schedule "$client_proof" >/dev/null 2>&1 || true
fi

exit 0
