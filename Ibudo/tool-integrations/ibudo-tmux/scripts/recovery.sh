#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
recovery_lock=""
recovery_lock_acquiring=0
recovery_lock_signal_status=""
result_file=""
sync_pid=""
tick_proof=""
tick_lease=""
tick_epoch=""
tick_complete=1
schedule_proof=""
schedule_lease=""
schedule_epoch=""
schedule_complete=1

release_recovery_lock() {
  [ -n "$recovery_lock" ] || return 0
  tmux wait-for -U "$recovery_lock" 2>/dev/null || true
  recovery_lock=""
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

lock_recovery() {
  lock_name="ibudo-tmux-recovery-$1"
  recovery_lock_acquiring=1
  if tmux wait-for -L "$lock_name" 2>/dev/null; then
    recovery_lock="$lock_name"
    recovery_lock_acquiring=0
    [ -z "$recovery_lock_signal_status" ] || exit "$recovery_lock_signal_status"
  else
    recovery_lock_acquiring=0
    [ -z "$recovery_lock_signal_status" ] || exit "$recovery_lock_signal_status"
    return 1
  fi
  if [ -n "${IBUDO_TMUX_LOCK_READY_FILE:-}" ]; then
    printf '%s\n' "$lock_name" >"$IBUDO_TMUX_LOCK_READY_FILE"
    while [ -e "${IBUDO_TMUX_LOCK_HOLD_FILE:-}" ]; do sleep 0.01; done
  fi
}

unlock_recovery() {
  release_recovery_lock
}

enabled() {
  [ "$(option_get "@ibudo-tmux-enabled")" = "on" ] &&
    [ "$(option_get "@ibudo-tmux-runtime-state")" != inactive ]
}

epoch_matches() {
  [ -n "$2" ] && [ "$2" = "$(option_get "@ibudo-tmux-client-$1-epoch")" ]
}

bounded_value() {
  value="$1"
  [ -n "$value" ] || return 1
  [ "${#value}" -le 512 ] || return 1
  case "$value" in
    *[[:cntrl:]]*) return 1 ;;
  esac
}

mapping_complete() {
  proof="$1"
  case "$proof" in
    *[!0-9a-f]*|'') return 1 ;;
  esac
  [ "${#proof}" -eq 64 ] || return 1
  for suffix in epoch socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary; do
    bounded_value "$(option_get "@ibudo-tmux-client-$proof-$suffix")" || return 1
  done
  epoch="$(option_get "@ibudo-tmux-client-$proof-epoch")"
  case "$epoch" in
    *[!0-9a-f]*|'') return 1 ;;
  esac
  [ "${#epoch}" -eq 64 ] || return 1
  [ "$(option_get "@ibudo-tmux-client-$proof-primary")" = "$proof" ] || return 1
  case "$(option_get "@ibudo-tmux-client-$proof-socket")" in
    /*) ;;
    *) return 1 ;;
  esac
  case "$(option_get "@ibudo-tmux-client-$proof-tmux-socket")" in
    /*) ;;
    *) return 1 ;;
  esac
  case "$(option_get "@ibudo-tmux-client-$proof-tmux-pid")" in
    *[!0-9]*|'') return 1 ;;
  esac
  session_id="$(option_get "@ibudo-tmux-client-$proof-session")"
  case "$session_id" in
    \$*) session_number="${session_id#\$}" ;;
    *) return 1 ;;
  esac
  case "$session_number" in
    *[!0-9]*|'') return 1 ;;
  esac
  window_id="$(option_get "@ibudo-tmux-client-$proof-window")"
  case "$window_id" in
    @*) window_number="${window_id#@}" ;;
    *) return 1 ;;
  esac
  case "$window_number" in
    *[!0-9]*|'') return 1 ;;
  esac
  tmux_pane="$(option_get "@ibudo-tmux-client-$proof-tmux-pane")"
  case "$tmux_pane" in
    %*) pane_number="${tmux_pane#%}" ;;
    *) return 1 ;;
  esac
  case "$pane_number" in
    *[!0-9]*|'') return 1 ;;
  esac
  case "$(option_get "@ibudo-tmux-client-$proof-tty")" in
    /dev/*) ;;
    *) return 1 ;;
  esac
  case "$(option_get "@ibudo-tmux-client-$proof-pane-tty")" in
    /dev/*) ;;
    *) return 1 ;;
  esac
  live_socket="$(tmux display-message -p '#{socket_path}' 2>/dev/null || true)"
  live_pid="$(tmux display-message -p '#{pid}' 2>/dev/null || true)"
  bounded_value "$live_socket" || return 1
  bounded_value "$live_pid" || return 1
  case "$live_socket" in
    /*) ;;
    *) return 1 ;;
  esac
  case "$live_pid" in
    *[!0-9]*|'') return 1 ;;
  esac
  [ "$(option_get "@ibudo-tmux-client-$proof-tmux-socket")" = "$live_socket" ] || return 1
  [ "$(option_get "@ibudo-tmux-client-$proof-tmux-pid")" = "$live_pid" ]
}

client_route() {
  proof="$1"
  name="$(option_get "@ibudo-tmux-client-$proof-name")"
  tty="$(option_get "@ibudo-tmux-client-$proof-tty")"
  route="$(tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}|#{client_tty}|#{client_session}|#{client_pid}' 2>/dev/null |
    awk -F'|' -v name="$name" -v tty="$tty" '$1 == name && $2 == tty { found += 1; route = $0 } END { if (found == 1) print route }')"
  [ -n "$route" ] || return 1
  current_client_name="$(printf '%s\n' "$route" | awk -F'|' '{ print $1 }')"
  current_client_tty="$(printf '%s\n' "$route" | awk -F'|' '{ print $2 }')"
  current_session_name="$(printf '%s\n' "$route" | awk -F'|' '{ print $3 }')"
  current_client_pid="$(printf '%s\n' "$route" | awk -F'|' '{ print $4 }')"
  current_session_id="$(tmux display-message -p -t "$current_session_name:" '#{session_id}' 2>/dev/null || true)"
  current_window_id="$(tmux display-message -p -t "$current_session_name:" '#{window_id}' 2>/dev/null || true)"
  current_pane_id="$(tmux display-message -p -t "$current_session_name:" '#{pane_id}' 2>/dev/null || true)"
  current_pane_tty="$(tmux display-message -p -t "$current_session_name:" '#{pane_tty}' 2>/dev/null || true)"
  case "$current_client_pid" in
    *[!0-9]*|'') return 1 ;;
  esac
  [ -n "$current_session_id" ] && [ -n "$current_window_id" ] &&
    [ -n "$current_pane_id" ] && [ -n "$current_pane_tty" ]
}

process_environment_get() {
  pid="$1"
  name="$2"
  ps eww -p "$pid" 2>/dev/null |
    tr ' ' '\n' |
    awk -v name="$name" 'index($0, name "=") == 1 { print substr($0, length(name) + 2); exit }'
}

current_client_route() {
  current_ibudo_socket="$(process_environment_get "$current_client_pid" IBUDO_SOCKET_PATH)"
  client_namespace="$(process_environment_get "$current_client_pid" IBUDO_NAMESPACE)"
  if [ -z "$current_ibudo_socket" ]; then
    current_ibudo_socket="$("$plugin_root/bin/ibudo-tmux" discovery-socket "$client_namespace")" || return 1
  fi
  current_app_boot_id="$(process_environment_get "$current_client_pid" IBUDO_APP_BOOT_ID)"
  current_workspace_id="$(process_environment_get "$current_client_pid" IBUDO_WORKSPACE_ID)"
  current_workspace_tab_id="$(process_environment_get "$current_client_pid" IBUDO_WORKSPACE_TAB_ID)"
  current_ibudo_pane_id="$(process_environment_get "$current_client_pid" IBUDO_PANE_ID)"
  bounded_value "$current_ibudo_socket" || return 1
  bounded_value "$current_app_boot_id" || return 1
  bounded_value "$current_workspace_id" || return 1
  bounded_value "$current_workspace_tab_id" || return 1
  bounded_value "$current_ibudo_pane_id" || return 1
  case "$current_ibudo_socket" in
    /*) ;;
    *) return 1 ;;
  esac
}

clear_lease() {
  proof="$1"
  option_set "@ibudo-tmux-recovery-active-$proof" off
  option_unset "@ibudo-tmux-recovery-lease-$proof"
  option_unset "@ibudo-tmux-recovery-epoch-$proof"
  option_unset "@ibudo-tmux-recovery-next-delay-$proof"
}

clear_recovery_metadata() {
  proof="$1"
  option_unset "@ibudo-tmux-recovery-reason-$proof"
  option_unset "@ibudo-tmux-recovery-attempt-$proof"
  option_unset "@ibudo-tmux-recovery-was-suspended-$proof"
}

mark_suspended() {
  proof="$1"
  option_set "@ibudo-tmux-recovery-state-$proof" suspended
  option_set "@ibudo-tmux-recovery-reason-$proof" route_unavailable
  option_set "@ibudo-tmux-recovery-was-suspended-$proof" on
}

prepare_recovery_attempt() {
  proof="$1"
  reason="$2"
  attempt="$(option_get "@ibudo-tmux-recovery-attempt-$proof")"
  case "$attempt" in
    ''|*[!0-9]*) attempt=0 ;;
  esac
  attempt=$((attempt + 1))
  [ "$attempt" -le 100 ] || attempt=100
  option_set "@ibudo-tmux-recovery-attempt-$proof" "$attempt"
  [ -n "$(option_get "@ibudo-tmux-recovery-reason-$proof")" ] ||
    option_set "@ibudo-tmux-recovery-reason-$proof" "$reason"
}

ensure_recovery_metadata() {
  proof="$1"
  [ -n "$(option_get "@ibudo-tmux-recovery-reason-$proof")" ] ||
    option_set "@ibudo-tmux-recovery-reason-$proof" endpoint_unavailable
  attempt="$(option_get "@ibudo-tmux-recovery-attempt-$proof")"
  case "$attempt" in
    ''|*[!0-9]*) option_set "@ibudo-tmux-recovery-attempt-$proof" 1 ;;
    *)
      [ "$attempt" -ge 1 ] && [ "$attempt" -le 100 ] ||
        option_set "@ibudo-tmux-recovery-attempt-$proof" 1
      ;;
  esac
}

clear_lease_if_owner() {
  proof="$1"
  lease="$2"
  observed_epoch="$3"
  [ "$(option_get "@ibudo-tmux-recovery-active-$proof")" = on ] || return 0
  [ "$(option_get "@ibudo-tmux-recovery-lease-$proof")" = "$lease" ] || return 0
  [ "$(option_get "@ibudo-tmux-recovery-epoch-$proof")" = "$observed_epoch" ] || return 0
  clear_lease "$proof"
}

rollback_scheduled_lease() {
  proof="$1"
  lease="$2"
  observed_epoch="$3"
  [ "$(option_get "@ibudo-tmux-recovery-lease-$proof")" = "$lease" ] || return 0
  [ "$(option_get "@ibudo-tmux-recovery-epoch-$proof")" = "$observed_epoch" ] || return 0
  clear_lease "$proof"
}

cleanup_recovery() {
  if [ "$tick_complete" != 1 ] && [ -n "$tick_proof" ]; then
    clear_lease_if_owner "$tick_proof" "$tick_lease" "$tick_epoch"
  fi
  if [ -n "$sync_pid" ]; then
    kill "$sync_pid" 2>/dev/null || true
    wait "$sync_pid" 2>/dev/null || true
    sync_pid=""
  fi
  [ -z "$result_file" ] || rm -f "$result_file"
  if [ "$schedule_complete" != 1 ] && [ -n "$schedule_proof" ]; then
    rollback_scheduled_lease "$schedule_proof" "$schedule_lease" "$schedule_epoch"
  fi
  release_recovery_lock
}

handle_signal() {
  signal_status="$1"
  if [ "$recovery_lock_acquiring" = 1 ]; then
    recovery_lock_signal_status="$signal_status"
    return 0
  fi
  exit "$signal_status"
}

secure_result_file() {
  (umask 077; mktemp "${TMPDIR:-/tmp}/ibudo-tmux-recovery.XXXXXX")
}

trap cleanup_recovery EXIT
trap 'handle_signal 129' HUP
trap 'handle_signal 130' INT
trap 'handle_signal 143' TERM

start_lease() {
  proof="$1"
  observed_epoch="$2"
  delay="$3"
  seconds="$(option_get "@ibudo-tmux-recovery-seconds")"
  case "$seconds" in
    ''|*[!0-9]*) seconds=5 ;;
  esac
  [ "$seconds" -le 15 ] || seconds=15
  [ "$seconds" -ge 1 ] || seconds=1
  [ "$delay" = immediate ] && seconds=0
  prepare_recovery_attempt "$proof" endpoint_unavailable
  lease="$(printf '%s' "$proof|$observed_epoch|$$|$(date +%s)" | shasum -a 256 | awk '{print $1}')"
  schedule_proof="$proof"
  schedule_lease="$lease"
  schedule_epoch="$observed_epoch"
  schedule_complete=0
  option_set "@ibudo-tmux-recovery-lease-$proof" "$lease"
  option_set "@ibudo-tmux-recovery-epoch-$proof" "$observed_epoch"
  option_set "@ibudo-tmux-recovery-state-$proof" discovering
  option_set "@ibudo-tmux-recovery-next-delay-$proof" "$seconds"
  option_set "@ibudo-tmux-recovery-active-$proof" on
  if [ -n "${IBUDO_TMUX_SCHEDULE_READY_FILE:-}" ]; then
    printf '%s\n' recovery >"$IBUDO_TMUX_SCHEDULE_READY_FILE"
    while [ -e "${IBUDO_TMUX_SCHEDULE_HOLD_FILE:-}" ]; do sleep 0.01; done
  fi
  tmux run-shell -b -d "$seconds" "$plugin_root/scripts/recovery.sh tick $proof $lease $observed_epoch" 2>/dev/null || {
    clear_lease_if_owner "$proof" "$lease" "$observed_epoch"
    schedule_complete=1
    return 0
  }
  schedule_complete=1
}

handoff_unacknowledged_mapping() {
  proof="$1"
  lease="$2"
  observed_epoch="$3"
  lock_recovery "$proof" || return 0
  current_epoch="$(option_get "@ibudo-tmux-client-$proof-epoch")"
  registered_epoch="$(option_get "@ibudo-tmux-client-$proof-registered-epoch")"
  current_recovery_lease="$(option_get "@ibudo-tmux-recovery-lease-$proof")"
  current_recovery_epoch="$(option_get "@ibudo-tmux-recovery-epoch-$proof")"
  if [ "$(option_get "@ibudo-tmux-recovery-active-$proof")" = on ] &&
    [ -n "$current_recovery_lease" ] &&
    [ "$current_recovery_lease" != "$lease" ] &&
    [ "$current_recovery_epoch" = "$current_epoch" ]; then
    tick_complete=1
    unlock_recovery "$proof"
    return 0
  fi
  clear_lease "$proof"
  tick_complete=1
  retry_epoch=""
  if [ "$current_epoch" = "$observed_epoch" ]; then
    retry_epoch="$observed_epoch"
  elif [ "$registered_epoch" != "$current_epoch" ]; then
    retry_epoch="$current_epoch"
  fi
  if enabled && epoch_matches "$proof" "$retry_epoch" &&
    mapping_complete "$proof" && client_route "$proof" && current_client_route; then
    if enabled && epoch_matches "$proof" "$retry_epoch"; then
      start_lease "$proof" "$retry_epoch" retry
    fi
  elif [ -n "$current_epoch" ] &&
    [ "$(option_get "@ibudo-tmux-client-$proof-registered-epoch")" != "$current_epoch" ]; then
    mark_suspended "$proof"
  fi
  unlock_recovery "$proof"
}

cancel() {
  proof="$1"
  observed_epoch="${2:-}"
  [ -z "$observed_epoch" ] || epoch_matches "$proof" "$observed_epoch" || exit 0
  lock_recovery "$proof" || exit 0
  if [ -n "$observed_epoch" ] && ! epoch_matches "$proof" "$observed_epoch"; then
    unlock_recovery "$proof"
    exit 0
  fi
  # Same options as clear_lease, the state unset and clear_recovery_metadata, in one tmux call.
  tmux set-option -gq "@ibudo-tmux-recovery-active-$proof" off \; \
    set-option -gu "@ibudo-tmux-recovery-lease-$proof" \; \
    set-option -gu "@ibudo-tmux-recovery-epoch-$proof" \; \
    set-option -gu "@ibudo-tmux-recovery-next-delay-$proof" \; \
    set-option -gu "@ibudo-tmux-recovery-state-$proof" \; \
    set-option -gu "@ibudo-tmux-recovery-reason-$proof" \; \
    set-option -gu "@ibudo-tmux-recovery-attempt-$proof" \; \
    set-option -gu "@ibudo-tmux-recovery-was-suspended-$proof" 2>/dev/null || true
  unlock_recovery "$proof"
}

schedule() {
  proof="$1"
  observed_epoch="${2:-}"
  delay="${3:-retry}"
  enabled || { cancel "$proof"; exit 0; }
  [ -n "$observed_epoch" ] || observed_epoch="$(option_get "@ibudo-tmux-client-$proof-epoch")"
  epoch_matches "$proof" "$observed_epoch" || exit 0
  mapping_complete "$proof" || { clear_lease "$proof"; mark_suspended "$proof"; exit 0; }
  client_route "$proof" || { clear_lease "$proof"; mark_suspended "$proof"; exit 0; }
  current_client_route || { clear_lease "$proof"; mark_suspended "$proof"; exit 0; }
  lock_recovery "$proof" || exit 0
  if [ "$(option_get "@ibudo-tmux-recovery-active-$proof")" = on ]; then
    unlock_recovery "$proof"
    exit 0
  fi
  if ! epoch_matches "$proof" "$observed_epoch"; then
    unlock_recovery "$proof"
    exit 0
  fi
  if ! enabled; then
    unlock_recovery "$proof"
    exit 0
  fi
  start_lease "$proof" "$observed_epoch" "$delay"
  unlock_recovery "$proof"
}

wake() {
  proof="$1"
  observed_epoch="$2"
  enabled || { cancel "$proof" "$observed_epoch"; exit 0; }
  epoch_matches "$proof" "$observed_epoch" || exit 0
  mapping_complete "$proof" || {
    clear_lease "$proof"
    mark_suspended "$proof"
    exit 0
  }
  client_route "$proof" || {
    clear_lease "$proof"
    mark_suspended "$proof"
    exit 0
  }
  current_client_route || {
    clear_lease "$proof"
    mark_suspended "$proof"
    exit 0
  }
  lock_recovery "$proof" || exit 0
  if ! epoch_matches "$proof" "$observed_epoch"; then
    unlock_recovery "$proof"
    exit 0
  fi
  if [ "$(option_get "@ibudo-tmux-recovery-active-$proof")" = on ] &&
    [ "$(option_get "@ibudo-tmux-recovery-epoch-$proof")" = "$observed_epoch" ] &&
    [ -n "$(option_get "@ibudo-tmux-recovery-lease-$proof")" ]; then
    unlock_recovery "$proof"
    exit 0
  fi
  clear_lease "$proof"
  [ -n "$(option_get "@ibudo-tmux-recovery-reason-$proof")" ] ||
    option_set "@ibudo-tmux-recovery-reason-$proof" route_changed
  if ! enabled || ! epoch_matches "$proof" "$observed_epoch"; then
    unlock_recovery "$proof"
    exit 0
  fi
  start_lease "$proof" "$observed_epoch" immediate
  unlock_recovery "$proof"
}

tick() {
  proof="$1"
  lease="$2"
  observed_epoch="$3"
  [ "$lease" = "$(option_get "@ibudo-tmux-recovery-lease-$proof")" ] || exit 0
  [ "$observed_epoch" = "$(option_get "@ibudo-tmux-recovery-epoch-$proof")" ] || exit 0
  tick_proof="$proof"
  tick_lease="$lease"
  tick_epoch="$observed_epoch"
  tick_complete=0
  enabled || { cancel "$proof" "$observed_epoch"; exit 0; }
  epoch_matches "$proof" "$observed_epoch" || exit 0
  mapping_complete "$proof" || { clear_lease_if_owner "$proof" "$lease" "$observed_epoch"; tick_complete=1; mark_suspended "$proof"; exit 0; }
  client_route "$proof" || { clear_lease_if_owner "$proof" "$lease" "$observed_epoch"; tick_complete=1; mark_suspended "$proof"; exit 0; }
  current_client_route || { clear_lease_if_owner "$proof" "$lease" "$observed_epoch"; tick_complete=1; mark_suspended "$proof"; exit 0; }
  ensure_recovery_metadata "$proof"
  result_file="$(secure_result_file)" || exit 1
  IBUDO_NAMESPACE="$client_namespace" \
  IBUDO_TMUX_RECOVERY=1 \
  IBUDO_TMUX_RECOVERY_REASON="$(option_get "@ibudo-tmux-recovery-reason-$proof")" \
  IBUDO_TMUX_RECOVERY_ATTEMPT="$(option_get "@ibudo-tmux-recovery-attempt-$proof")" \
  IBUDO_TMUX_RECOVERY_WAS_SUSPENDED="$(option_get "@ibudo-tmux-recovery-was-suspended-$proof")" \
  IBUDO_TMUX_BINDING_EPOCH="$observed_epoch" \
  IBUDO_TMUX_RESULT_FILE="$result_file" \
  IBUDO_TMUX_SOCKET_PATH="$(option_get "@ibudo-tmux-client-$proof-tmux-socket")" \
  IBUDO_TMUX_SERVER_PID="$(option_get "@ibudo-tmux-client-$proof-tmux-pid")" \
  IBUDO_TMUX_CLIENT_NAME="$current_client_name" \
  IBUDO_TMUX_CLIENT_TTY="$current_client_tty" \
  IBUDO_TMUX_CLIENT_PID="$current_client_pid" \
  IBUDO_TMUX_SESSION_ID="$current_session_id" \
  IBUDO_TMUX_WINDOW_ID="$current_window_id" \
  IBUDO_TMUX_PANE_ID="$current_pane_id" \
  IBUDO_TMUX_PANE_TTY="$current_pane_tty" \
  IBUDO_TMUX_RECOVERY_SOCKET_PATH="$current_ibudo_socket" \
  IBUDO_TMUX_RECOVERY_APP_BOOT_ID="$current_app_boot_id" \
  IBUDO_TMUX_RECOVERY_WORKSPACE_ID="$current_workspace_id" \
  IBUDO_TMUX_RECOVERY_WORKSPACE_TAB_ID="$current_workspace_tab_id" \
  IBUDO_TMUX_RECOVERY_PANE_ID="$current_ibudo_pane_id" \
  "$plugin_root/scripts/sync.sh" register "$proof" "$observed_epoch" >/dev/null 2>&1 &
  sync_pid=$!
  wait "$sync_pid" 2>/dev/null || true
  sync_pid=""
  result="$(cat "$result_file" 2>/dev/null || true)"
  rm -f "$result_file"
  result_file=""
  result_status="${result%%:*}"
  result_epoch="${result#*:}"
  [ "$result_epoch" != "$result" ] || result_epoch=""
  [ -n "$result_epoch" ] || { handoff_unacknowledged_mapping "$proof" "$lease" "$observed_epoch"; exit 0; }
  epoch_matches "$proof" "$result_epoch" || { handoff_unacknowledged_mapping "$proof" "$lease" "$observed_epoch"; exit 0; }
  lock_recovery "$proof" || exit 0
  if [ "$lease" != "$(option_get "@ibudo-tmux-recovery-lease-$proof")" ] ||
    [ "$observed_epoch" != "$(option_get "@ibudo-tmux-recovery-epoch-$proof")" ]; then
    unlock_recovery "$proof"
    exit 0
  fi
  if ! epoch_matches "$proof" "$result_epoch"; then
    unlock_recovery "$proof"
    handoff_unacknowledged_mapping "$proof" "$lease" "$observed_epoch"
    exit 0
  fi
  if [ "$result_status" = ok ]; then
    tick_complete=1
    clear_lease "$proof"
    option_set "@ibudo-tmux-recovery-state-$proof" registered
    clear_recovery_metadata "$proof"
    option_set "@ibudo-tmux-heartbeat-failures-$proof" 0
    "$plugin_root/scripts/heartbeat.sh" schedule "$proof" "$result_epoch" >/dev/null 2>&1 || true
    unlock_recovery "$proof"
  else
    tick_complete=1
    clear_lease "$proof"
    if enabled && epoch_matches "$proof" "$result_epoch" && mapping_complete "$proof" &&
      client_route "$proof" && current_client_route; then
      if enabled && epoch_matches "$proof" "$result_epoch"; then
        start_lease "$proof" "$result_epoch" retry
      fi
    fi
    unlock_recovery "$proof"
  fi
}

case "${1:-schedule}" in
  schedule)
    [ -n "${2:-}" ] || exit 0
    schedule "$2" "${3:-}" retry
    ;;
  wake)
    [ -n "${2:-}" ] || exit 0
    [ -n "${3:-}" ] || exit 0
    wake "$2" "$3"
    ;;
  tick)
    [ -n "${2:-}" ] || exit 0
    [ -n "${3:-}" ] || exit 0
    [ -n "${4:-}" ] || exit 0
    tick "$2" "$3" "$4"
    ;;
  cancel)
    [ -n "${2:-}" ] || exit 0
    cancel "$2" "${3:-}"
    ;;
esac

exit 0
