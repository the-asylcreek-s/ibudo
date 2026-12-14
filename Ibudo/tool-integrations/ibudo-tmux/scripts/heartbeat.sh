#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
status_file=""
helper_pid=""
tick_client_proof=""
tick_lease=""
tick_epoch=""
tick_complete=1
schedule_client_proof=""
schedule_lease=""
schedule_epoch=""
schedule_complete=1

option_get() {
  tmux show-options -gqv "$1" 2>/dev/null || true
}

# read_options var=@option ...
# One tmux call fills every var with its global option value (empty when unset).
read_options() {
  ro_args=""
  for ro_pair in "$@"; do
    ro_args="$ro_args show-options -gqv ${ro_pair#*=} ; display-message -p ibudo-option-end ;"
  done
  # shellcheck disable=SC2086
  ro_output="$(tmux $ro_args 2>/dev/null; printf .)"
  ro_output="${ro_output%.}"
  for ro_pair in "$@"; do
    ro_value=""
    ro_seen=0
    while :; do
      case "$ro_output" in
        *'
'*) ro_line="${ro_output%%'
'*}"; ro_output="${ro_output#*'
'}" ;;
        *) ro_line="$ro_output"; ro_output="" ;;
      esac
      [ "$ro_line" != ibudo-option-end ] || break
      if [ "$ro_seen" = 1 ]; then ro_value="$ro_value
$ro_line"; else ro_value="$ro_line"; ro_seen=1; fi
      [ -n "$ro_output" ] || break
    done
    eval "${ro_pair%%=*}=\$ro_value"
  done
}

option_set() {
  tmux set-option -gq "$1" "$2" 2>/dev/null || true
}

option_unset() {
  tmux set-option -gu "$1" 2>/dev/null || true
}

enabled() {
  [ "$(option_get "@ibudo-tmux-enabled")" = "on" ] &&
    [ "$(option_get "@ibudo-tmux-runtime-state")" != inactive ]
}

mapped() {
  [ -n "$(option_get "@ibudo-tmux-client-$1-socket")" ] &&
    [ -n "$(option_get "@ibudo-tmux-client-$1-epoch")" ] &&
    [ "$(option_get "@ibudo-tmux-client-$1-registered-epoch")" = "$(option_get "@ibudo-tmux-client-$1-epoch")" ]
}

client_attached() {
  proof="$1"
  name="$(option_get "@ibudo-tmux-client-$proof-name")"
  tty="$(option_get "@ibudo-tmux-client-$proof-tty")"
  [ -n "$name" ] || return 1
  [ -n "$tty" ] || return 1
  tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}|#{client_tty}' 2>/dev/null |
    awk -F'|' -v name="$name" -v tty="$tty" '$1 == name && $2 == tty { found = 1 } END { exit(found ? 0 : 1) }'
}

clear_heartbeat_if_owner() {
  proof="$1"
  lease="$2"
  epoch="$3"
  [ "$(option_get "@ibudo-tmux-heartbeat-active-$proof")" = on ] || return 0
  [ "$(option_get "@ibudo-tmux-heartbeat-lease-$proof")" = "$lease" ] || return 0
  [ "$(option_get "@ibudo-tmux-heartbeat-epoch-$proof")" = "$epoch" ] || return 0
  option_set "@ibudo-tmux-heartbeat-active-$proof" off
  option_unset "@ibudo-tmux-heartbeat-lease-$proof"
  option_unset "@ibudo-tmux-heartbeat-epoch-$proof"
}

rollback_heartbeat_schedule() {
  proof="$1"
  lease="$2"
  epoch="$3"
  [ "$(option_get "@ibudo-tmux-heartbeat-lease-$proof")" = "$lease" ] || return 0
  [ "$(option_get "@ibudo-tmux-heartbeat-epoch-$proof")" = "$epoch" ] || return 0
  option_set "@ibudo-tmux-heartbeat-active-$proof" off
  option_unset "@ibudo-tmux-heartbeat-lease-$proof"
  option_unset "@ibudo-tmux-heartbeat-epoch-$proof"
}

cleanup_heartbeat() {
  if [ -n "$helper_pid" ]; then
    kill "$helper_pid" 2>/dev/null || true
    wait "$helper_pid" 2>/dev/null || true
    helper_pid=""
  fi
  [ -z "$status_file" ] || rm -f "$status_file"
  if [ "$tick_complete" != 1 ] && [ -n "$tick_client_proof" ]; then
    clear_heartbeat_if_owner "$tick_client_proof" "$tick_lease" "$tick_epoch"
  fi
  if [ "$schedule_complete" != 1 ] && [ -n "$schedule_client_proof" ]; then
    rollback_heartbeat_schedule "$schedule_client_proof" "$schedule_lease" "$schedule_epoch"
  fi
}

secure_status_file() {
  (umask 077; mktemp "${TMPDIR:-/tmp}/ibudo-tmux-heartbeat.XXXXXX")
}

trap cleanup_heartbeat EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

schedule() {
  client_proof="$1"
  observed_epoch="${2:-}"
  enabled || exit 0
  mapped "$client_proof" || exit 0
  [ -n "$observed_epoch" ] || observed_epoch="$(option_get "@ibudo-tmux-client-$client_proof-epoch")"
  [ "$observed_epoch" = "$(option_get "@ibudo-tmux-client-$client_proof-epoch")" ] || exit 0
  [ "$(option_get "@ibudo-tmux-recovery-active-$client_proof")" != on ] || exit 0
  [ "$(option_get "@ibudo-tmux-heartbeat-active-$client_proof")" = "on" ] && exit 0
  seconds="$(option_get "@ibudo-tmux-heartbeat-seconds")"
  case "$seconds" in
    ''|*[!0-9]*) seconds=10 ;;
  esac
  [ "$seconds" -ge 1 ] || seconds=1
  [ "$seconds" -le 300 ] || seconds=300
  lease="$(printf '%s' "$client_proof|$$|$(date +%s)" | shasum -a 256 | awk '{print $1}')"
  schedule_client_proof="$client_proof"
  schedule_lease="$lease"
  schedule_epoch="$observed_epoch"
  schedule_complete=0
  option_set "@ibudo-tmux-heartbeat-lease-$client_proof" "$lease"
  option_set "@ibudo-tmux-heartbeat-epoch-$client_proof" "$observed_epoch"
  option_set "@ibudo-tmux-heartbeat-active-$client_proof" "on"
  if [ -n "${IBUDO_TMUX_SCHEDULE_READY_FILE:-}" ]; then
    printf '%s\n' heartbeat >"$IBUDO_TMUX_SCHEDULE_READY_FILE"
    while [ -e "${IBUDO_TMUX_SCHEDULE_HOLD_FILE:-}" ]; do sleep 0.01; done
  fi
  tmux run-shell -b -d "$seconds" "$plugin_root/scripts/heartbeat.sh tick $client_proof $lease $observed_epoch" 2>/dev/null || {
    clear_heartbeat_if_owner "$client_proof" "$lease" "$observed_epoch"
    schedule_complete=1
    return 0
  }
  schedule_complete=1
}

tick() {
  client_proof="$1"
  lease="${2:-}"
  observed_epoch="${3:-}"
  current_lease="$(option_get "@ibudo-tmux-heartbeat-lease-$client_proof")"
  [ -n "$lease" ] || exit 0
  [ "$lease" = "$current_lease" ] || exit 0
  [ -n "$observed_epoch" ] || exit 0
  [ "$observed_epoch" = "$(option_get "@ibudo-tmux-client-$client_proof-epoch")" ] || exit 0
  [ "$observed_epoch" = "$(option_get "@ibudo-tmux-heartbeat-epoch-$client_proof")" ] || exit 0
  tick_client_proof="$client_proof"
  tick_lease="$lease"
  tick_epoch="$observed_epoch"
  tick_complete=0
  enabled || { clear_heartbeat_if_owner "$client_proof" "$lease" "$observed_epoch"; tick_complete=1; exit 0; }
  mapped "$client_proof" || { clear_heartbeat_if_owner "$client_proof" "$lease" "$observed_epoch"; tick_complete=1; exit 0; }
  if ! client_attached "$client_proof"; then
    clear_heartbeat_if_owner "$client_proof" "$lease" "$observed_epoch"
    tick_complete=1
    "$plugin_root/scripts/unregister.sh" run "$client_proof" "$observed_epoch" >/dev/null 2>&1 || true
    exit 0
  fi

  mapping_prefix="@ibudo-tmux-client-$client_proof"
  read_options \
    ibudo_socket="$mapping_prefix-socket" app_boot_id="$mapping_prefix-app-boot" \
    workspace_id="$mapping_prefix-workspace" workspace_tab_id="$mapping_prefix-workspace-tab" \
    ibudo_pane_id="$mapping_prefix-pane" socket_path="$mapping_prefix-tmux-socket" \
    server_pid="$mapping_prefix-tmux-pid" session_id="$mapping_prefix-session" \
    window_id="$mapping_prefix-window" tmux_pane="$mapping_prefix-tmux-pane" \
    client_name="$mapping_prefix-name" client_tty="$mapping_prefix-tty" \
    pane_tty="$mapping_prefix-pane-tty" helper="@ibudo-tmux-helper"
  [ -n "$ibudo_socket" ] || { clear_heartbeat_if_owner "$client_proof" "$lease" "$observed_epoch"; tick_complete=1; exit 0; }

  status_file="$(secure_status_file)" || exit 1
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
  "$helper" heartbeat >/dev/null 2>&1 &
  helper_pid=$!
  wait "$helper_pid" 2>/dev/null || true
  helper_pid=""

  status="$(cat "$status_file" 2>/dev/null || true)"
  rm -f "$status_file"
  status_file=""
  [ "$observed_epoch" = "$(option_get "@ibudo-tmux-client-$client_proof-epoch")" ] || exit 0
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
      clear_heartbeat_if_owner "$client_proof" "$lease" "$observed_epoch"
      tick_complete=1
      "$plugin_root/scripts/recovery.sh" schedule "$client_proof" "$observed_epoch" >/dev/null 2>&1 || true
      exit 0
    fi
  fi

  [ "$lease" = "$(option_get "@ibudo-tmux-heartbeat-lease-$client_proof")" ] || exit 0
  clear_heartbeat_if_owner "$client_proof" "$lease" "$observed_epoch"
  tick_complete=1
  schedule "$client_proof" "$observed_epoch"
}

case "${1:-schedule}" in
  schedule)
    [ -n "${2:-}" ] || exit 0
    schedule "$2" "${3:-}"
    ;;
  tick)
    [ -n "${2:-}" ] || exit 0
    [ -n "${3:-}" ] || exit 0
    [ -n "${4:-}" ] || exit 0
    tick "$2" "$3" "$4"
    ;;
esac

exit 0
