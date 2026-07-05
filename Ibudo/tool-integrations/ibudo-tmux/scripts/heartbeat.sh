#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"

option_get() {
  tmux show-options -gqv "$1" 2>/dev/null || true
}

option_set() {
  tmux set-option -gq "$1" "$2" 2>/dev/null || true
}

option_unset() {
  tmux set-option -gu "$1" 2>/dev/null || true
}

enabled() {
  [ "$(option_get "@ibudo-tmux-enabled")" = "on" ]
}

mapped() {
  [ -n "$(option_get "@ibudo-tmux-client-$1-socket")" ]
}

schedule() {
  client_proof="$1"
  enabled || exit 0
  mapped "$client_proof" || exit 0
  [ "$(option_get "@ibudo-tmux-heartbeat-active-$client_proof")" = "on" ] && exit 0
  seconds="$(option_get "@ibudo-tmux-heartbeat-seconds")"
  case "$seconds" in
    ''|*[!0-9]*) seconds=10 ;;
  esac
  lease="$(printf '%s' "$client_proof|$$|$(date +%s)" | shasum -a 256 | awk '{print $1}')"
  option_set "@ibudo-tmux-heartbeat-active-$client_proof" "on"
  option_set "@ibudo-tmux-heartbeat-lease-$client_proof" "$lease"
  tmux run-shell -b -d "$seconds" "$plugin_root/scripts/heartbeat.sh tick $client_proof $lease" 2>/dev/null || true
}

tick() {
  client_proof="$1"
  lease="${2:-}"
  current_lease="$(option_get "@ibudo-tmux-heartbeat-lease-$client_proof")"
  [ -n "$lease" ] || exit 0
  [ "$lease" = "$current_lease" ] || exit 0
  enabled || { option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"; option_unset "@ibudo-tmux-heartbeat-lease-$client_proof"; exit 0; }
  mapped "$client_proof" || { option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"; option_unset "@ibudo-tmux-heartbeat-lease-$client_proof"; exit 0; }

  ibudo_socket="$(option_get "@ibudo-tmux-client-$client_proof-socket")"
  app_boot_id="$(option_get "@ibudo-tmux-client-$client_proof-app-boot")"
  workspace_id="$(option_get "@ibudo-tmux-client-$client_proof-workspace")"
  workspace_tab_id="$(option_get "@ibudo-tmux-client-$client_proof-workspace-tab")"
  ibudo_pane_id="$(option_get "@ibudo-tmux-client-$client_proof-pane")"
  socket_path="$(option_get "@ibudo-tmux-client-$client_proof-tmux-socket")"
  server_pid="$(option_get "@ibudo-tmux-client-$client_proof-tmux-pid")"
  session_id="$(option_get "@ibudo-tmux-client-$client_proof-session")"
  window_id="$(option_get "@ibudo-tmux-client-$client_proof-window")"
  tmux_pane="$(option_get "@ibudo-tmux-client-$client_proof-tmux-pane")"
  client_name="$(option_get "@ibudo-tmux-client-$client_proof-name")"
  client_tty="$(option_get "@ibudo-tmux-client-$client_proof-tty")"
  pane_tty="$(option_get "@ibudo-tmux-client-$client_proof-pane-tty")"
  [ -n "$ibudo_socket" ] || { option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"; exit 0; }

  status_file="${TMPDIR:-/tmp}/ibudo-tmux-heartbeat-$$.status"
  IBUDO_SOCKET_PATH="$ibudo_socket" \
  IBUDO_APP_BOOT_ID="$app_boot_id" \
  IBUDO_WORKSPACE_ID="$workspace_id" \
  IBUDO_WORKSPACE_TAB_ID="$workspace_tab_id" \
  IBUDO_PANE_ID="$ibudo_pane_id" \
  IBUDO_TMUX_SOCKET_PATH="$socket_path" \
  IBUDO_TMUX_SERVER_PID="$server_pid" \
  IBUDO_TMUX_SESSION_ID="$session_id" \
  IBUDO_TMUX_WINDOW_ID="$window_id" \
  IBUDO_TMUX_PANE_ID="$tmux_pane" \
  IBUDO_TMUX_CLIENT_NAME="$client_name" \
  IBUDO_TMUX_CLIENT_TTY="$client_tty" \
  IBUDO_TMUX_PANE_TTY="$pane_tty" \
  IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
  IBUDO_TMUX_INSTANCE_ID= \
  IBUDO_TMUX_STATUS_FILE="$status_file" \
  "$(option_get "@ibudo-tmux-helper")" heartbeat >/dev/null 2>&1 || true

  status="$(cat "$status_file" 2>/dev/null || true)"
  rm -f "$status_file"
  if [ "$status" = "ok" ]; then
    option_set "@ibudo-tmux-heartbeat-failures-$client_proof" "0"
  else
    failures="$(option_get "@ibudo-tmux-heartbeat-failures-$client_proof")"
    case "$failures" in
      ''|*[!0-9]*) failures=0 ;;
    esac
    failures=$((failures + 1))
    option_set "@ibudo-tmux-heartbeat-failures-$client_proof" "$failures"
    if [ "$failures" -ge 3 ]; then
      option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"
      option_unset "@ibudo-tmux-heartbeat-lease-$client_proof"
      exit 0
    fi
  fi

  [ "$lease" = "$(option_get "@ibudo-tmux-heartbeat-lease-$client_proof")" ] || exit 0
  option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"
  option_unset "@ibudo-tmux-heartbeat-lease-$client_proof"
  schedule "$client_proof"
}

case "${1:-schedule}" in
  schedule)
    [ -n "${2:-}" ] || exit 0
    schedule "$2"
    ;;
  tick)
    [ -n "${2:-}" ] || exit 0
    [ -n "${3:-}" ] || exit 0
    tick "$2" "$3"
    ;;
esac

exit 0
