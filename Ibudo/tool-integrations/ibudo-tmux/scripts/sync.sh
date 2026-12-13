#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
action="${1:-update}"
queue_mode=0
case "$action" in
  queue-register) action=register; queue_mode=1 ;;
  queue-update) action=update; queue_mode=1 ;;
esac
requested_proof="${2:-}"
requested_epoch="${3:-${IBUDO_TMUX_BINDING_EPOCH:-}}"
mapping_lock=""
mapping_lock_acquiring=0
mapping_lock_signal_status=""
runtime_lock=""
runtime_lock_acquiring=0
runtime_lock_signal_status=""
auto_seeded=0
status_file=""
helper_pid=""
helper_started=0
published_epoch=""
client_proof=""
base_epoch=""
sync_complete=0
queued_update="${IBUDO_TMUX_QUEUED_UPDATE:-}"
coalesced_epoch="${IBUDO_TMUX_COALESCED_EPOCH:-}"

tmux_get() {
  tmux display-message -p "$1" 2>/dev/null || true
}

refresh_client_route() {
  target_client="$1"
  [ -n "$target_client" ] || return 0
  client_route="$(tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}|#{client_tty}|#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' 2>/dev/null |
    awk -F'|' -v name="$target_client" '$1 == name { found += 1; route = $0 } END { if (found == 1) print route }')"
  [ -n "$client_route" ] || return 0
  IFS='|' read -r _ routed_client_tty routed_session_id routed_window_id routed_pane_id routed_pane_tty <<ROUTE
$client_route
ROUTE
  client_name="$target_client"
  [ -n "$routed_client_tty" ] && client_tty="$routed_client_tty"
  [ -n "$routed_session_id" ] && session_id="$routed_session_id"
  [ -n "$routed_window_id" ] && window_id="$routed_window_id"
  [ -n "$routed_pane_id" ] && pane_id="$routed_pane_id"
  [ -n "$routed_pane_tty" ] && pane_tty="$routed_pane_tty"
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

# unset_options @option ... ; set_options @option value ...
# Each runs as a single chained tmux call.
unset_options() {
  uo_remaining=$#
  while [ "$uo_remaining" -gt 0 ]; do
    set -- "$@" ';' set-option -gu "$1"
    shift
    uo_remaining=$((uo_remaining - 1))
  done
  [ "$#" -eq 0 ] || shift
  [ "$#" -eq 0 ] || tmux "$@" 2>/dev/null || true
}

set_options() {
  so_remaining=$(($# / 2))
  while [ "$so_remaining" -gt 0 ]; do
    set -- "$@" ';' set-option -gq "$1" "$2"
    shift 2
    so_remaining=$((so_remaining - 1))
  done
  [ "$#" -eq 0 ] || shift
  [ "$#" -eq 0 ] || tmux "$@" 2>/dev/null || true
}

hash_value() {
  printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
}

new_epoch() {
  hash_value "$1|$$|$(date +%s)|$(date +%N 2>/dev/null || true)"
}

# Joins words into a command line for `sh`; safe words stay bare, others are single-quoted.
shell_join() {
  join_out=""
  for join_arg in "$@"; do
    case "$join_arg" in
      '') join_word="''" ;;
      *[!A-Za-z0-9_.,:+/@-]*)
        join_rest="$join_arg"
        join_word=""
        while :; do
          case "$join_rest" in
            *\'*)
              join_word="$join_word${join_rest%%\'*}'\\''"
              join_rest="${join_rest#*\'}"
              ;;
            *) break ;;
          esac
        done
        join_word="'$join_word$join_rest'"
        ;;
      *) join_word="$join_arg" ;;
    esac
    join_out="$join_out${join_out:+ }$join_word"
  done
  printf '%s' "$join_out"
}

queue_sync() {
  command="$(shell_join \
    env \
    "IBUDO_TMUX_QUEUED_UPDATE=1" \
    "IBUDO_TMUX_HOOK_SCOPE=$hook_scope" \
    "IBUDO_TMUX_HOOK_CLIENT=$hook_client" \
    "IBUDO_TMUX_HOOK_SESSION=$hook_session_id" \
    "IBUDO_TMUX_HOOK_WINDOW=$hook_window_id" \
    "IBUDO_TMUX_HOOK_PANE=$hook_pane_id" \
    "IBUDO_TMUX_SOCKET_PATH=$socket_path" \
    "IBUDO_TMUX_SERVER_PID=$server_pid" \
    "IBUDO_TMUX_CLIENT_NAME=$client_name" \
    "IBUDO_TMUX_CLIENT_TTY=$client_tty" \
    "IBUDO_TMUX_SESSION_ID=$session_id" \
    "IBUDO_TMUX_WINDOW_ID=$window_id" \
    "IBUDO_TMUX_PANE_ID=$pane_id" \
    "IBUDO_TMUX_PANE_TTY=$pane_tty" \
    "$plugin_root/scripts/sync.sh" "$action" "$client_proof" "$observed_epoch")"
  tmux run-shell -b "$command" >/dev/null 2>&1
}

queue_current_update() {
  current_epoch="$1"
  pending_option="@ibudo-tmux-client-$client_proof-sync-pending"
  [ "$(option_get "$pending_option")" != "$current_epoch" ] || return 0
  [ "$(option_get "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$current_epoch" ] || return 0

  live_client_name="$(option_get "@ibudo-tmux-client-$client_proof-name")"
  live_socket_path="$(option_get "@ibudo-tmux-client-$client_proof-tmux-socket")"
  live_server_pid="$(option_get "@ibudo-tmux-client-$client_proof-tmux-pid")"
  [ -n "$live_client_name" ] || return 0
  [ -n "$live_socket_path" ] || return 0
  [ -n "$live_server_pid" ] || return 0

  option_set "$pending_option" "$current_epoch"
  release_runtime_lock
  release_mapping_lock
  IBUDO_TMUX_QUEUED_UPDATE=1 \
  IBUDO_TMUX_COALESCED_EPOCH="$current_epoch" \
  IBUDO_TMUX_RESULT_FILE= \
  IBUDO_TMUX_HOOK_SCOPE=client \
  IBUDO_TMUX_HOOK_CLIENT="$live_client_name" \
  IBUDO_TMUX_SOCKET_PATH="$live_socket_path" \
  IBUDO_TMUX_SERVER_PID="$live_server_pid" \
  IBUDO_TMUX_CLIENT_NAME="$live_client_name" \
  IBUDO_TMUX_CLIENT_TTY= \
  IBUDO_TMUX_SESSION_ID= \
  IBUDO_TMUX_WINDOW_ID= \
  IBUDO_TMUX_PANE_ID= \
  IBUDO_TMUX_PANE_TTY= \
    "$plugin_root/scripts/sync.sh" update "$client_proof" "$current_epoch" >/dev/null 2>&1 || true
  [ "$(option_get "$pending_option")" != "$current_epoch" ] || option_unset "$pending_option"
}

clear_coalesced_update() {
  [ -n "$coalesced_epoch" ] || return 0
  pending_option="@ibudo-tmux-client-$client_proof-sync-pending"
  [ "$(option_get "$pending_option")" != "$coalesced_epoch" ] || option_unset "$pending_option"
}

release_mapping_lock() {
  [ -n "$mapping_lock" ] || return 0
  tmux wait-for -U "$mapping_lock" 2>/dev/null || true
  mapping_lock=""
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

release_runtime_lock() {
  [ -n "$runtime_lock" ] || return 0
  tmux wait-for -U "$runtime_lock" 2>/dev/null || true
  runtime_lock=""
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

record_result() {
  [ -n "${IBUDO_TMUX_RESULT_FILE:-}" ] || return 0
  [ -f "$IBUDO_TMUX_RESULT_FILE" ] || return 0
  [ ! -L "$IBUDO_TMUX_RESULT_FILE" ] || return 0
  printf '%s' "$1" >"$IBUDO_TMUX_RESULT_FILE" 2>/dev/null || true
}

secure_status_file() {
  (umask 077; mktemp "${TMPDIR:-/tmp}/ibudo-tmux-sync.XXXXXX")
}

cleanup_sync() {
  if [ -n "$helper_pid" ]; then
    kill "$helper_pid" 2>/dev/null || true
    wait "$helper_pid" 2>/dev/null || true
    helper_pid=""
  fi
  [ -z "$status_file" ] || rm -f "$status_file"
  if [ "$sync_complete" != 1 ] && [ "$helper_started" = 1 ] && [ "$action" != unregister ] &&
    [ -n "$client_proof" ] && [ -n "$base_epoch" ] &&
    [ "$(option_get "@ibudo-tmux-client-$client_proof-epoch")" = "$base_epoch" ]; then
    if [ "$(option_get "@ibudo-tmux-heartbeat-active-$client_proof")" = on ]; then
      option_set "@ibudo-tmux-heartbeat-active-$client_proof" off
      option_unset "@ibudo-tmux-heartbeat-lease-$client_proof"
      option_unset "@ibudo-tmux-heartbeat-epoch-$client_proof"
    fi
    "$plugin_root/scripts/recovery.sh" wake "$client_proof" "$base_epoch" >/dev/null 2>&1 || true
  fi
  clear_coalesced_update
  release_mapping_lock
  release_runtime_lock
}

handle_signal() {
  signal_status="$1"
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

trap cleanup_sync EXIT
trap 'handle_signal 129' HUP
trap 'handle_signal 130' INT
trap 'handle_signal 143' TERM

bounded_env() {
  value="${1:-}"
  [ -n "$value" ] || return 1
  [ "${#value}" -le 512 ] || return 1
  case "$value" in
    *[[:cntrl:]]*) return 1 ;;
  esac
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
  read_options \
    mapped_socket="@ibudo-tmux-client-$proof-socket" \
    primary="@ibudo-tmux-client-$proof-primary"
  [ -n "$mapped_socket" ] || return 1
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
  [ -n "$client_name" ] && {
    mapped_client_name_proof "$client_name" && return 0
  }
  [ -n "$hook_client" ] && {
    mapped_client_or_tty_proof "$hook_client" && return 0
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
      $1 ~ /^@ibudo-tmux-client-/ && $1 ~ ("-" suffix "$") && ($2 == target || $2 == "\"" target "\"") {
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
      mapped_target_pane_proof && return 0
      mapped_target_window_proof && return 0
      mapped_target_session_proof && return 0
      mapped_hook_client_proof && return 0
      ;;
    window)
      mapped_target_window_proof && return 0
      mapped_target_pane_proof && return 0
      mapped_target_session_proof && return 0
      mapped_hook_client_proof && return 0
      ;;
    session)
      mapped_target_session_proof && return 0
      mapped_target_window_proof && return 0
      mapped_target_pane_proof && return 0
      mapped_hook_client_proof && return 0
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
    register) ;;
    update) ;;
    *) return 1 ;;
  esac
  client_count="$(tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}' 2>/dev/null | awk 'NF { count += 1 } END { print count + 0 }')"
  if [ "$action" = update ] && [ "$hook_scope" = client ] && [ "$client_count" -gt 1 ]; then
    [ "${IBUDO_TMUX_CURRENT_IDENTITY:-}" = 1 ] || return 1
  fi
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
  auto_seeded=1
}

append_client() {
  proof="$1"
  clients="$(option_get "@ibudo-tmux-clients")"
  case ",$clients," in
    *",$proof,"*) ;;
    ,,) option_set "@ibudo-tmux-clients" "$proof" ;;
    *) option_set "@ibudo-tmux-clients" "$clients,$proof" ;;
  esac
}

backup_committed_mapping() {
  prefix="@ibudo-tmux-client-$client_proof"
  backup_prefix="@ibudo-tmux-commit-backup-$client_proof"
  read_options \
    backup_registered="$prefix-registered-epoch" backup_socket="$prefix-socket" \
    backup_app_boot="$prefix-app-boot" backup_workspace="$prefix-workspace" \
    backup_workspace_tab="$prefix-workspace-tab" backup_pane="$prefix-pane" \
    backup_name="$prefix-name" backup_tty="$prefix-tty" backup_pane_tty="$prefix-pane-tty" \
    backup_tmux_socket="$prefix-tmux-socket" backup_tmux_pid="$prefix-tmux-pid" \
    backup_session="$prefix-session" backup_window="$prefix-window" \
    backup_tmux_pane="$prefix-tmux-pane" backup_primary="$prefix-primary"
  [ "$backup_registered" = "$current_epoch" ] || return 0
  set_options \
    "$backup_prefix-socket" "$backup_socket" "$backup_prefix-app-boot" "$backup_app_boot" \
    "$backup_prefix-workspace" "$backup_workspace" \
    "$backup_prefix-workspace-tab" "$backup_workspace_tab" "$backup_prefix-pane" "$backup_pane" \
    "$backup_prefix-name" "$backup_name" "$backup_prefix-tty" "$backup_tty" \
    "$backup_prefix-pane-tty" "$backup_pane_tty" "$backup_prefix-tmux-socket" "$backup_tmux_socket" \
    "$backup_prefix-tmux-pid" "$backup_tmux_pid" "$backup_prefix-session" "$backup_session" \
    "$backup_prefix-window" "$backup_window" "$backup_prefix-tmux-pane" "$backup_tmux_pane" \
    "$backup_prefix-primary" "$backup_primary" "$backup_prefix-epoch" "$current_epoch"
}

commit_client_mapping() {
  current_tty_proof="$1"
  current_pane_proof="$2"
  # One tmux call writes the mapping under the tty, pane and primary proofs.
  set --
  for mapping_slot in tty pane primary; do
    case "$mapping_slot" in
      tty) mapping_proof="$current_tty_proof" ;;
      pane) mapping_proof="$current_pane_proof" ;;
      primary) mapping_proof="$client_proof" ;;
    esac
    [ -n "$mapping_proof" ] || continue
    for mapping_suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary; do
      case "$mapping_suffix" in
        socket) mapping_value="$ibudo_socket" ;;
        app-boot) mapping_value="$app_boot_id" ;;
        workspace) mapping_value="$workspace_id" ;;
        workspace-tab) mapping_value="$workspace_tab_id" ;;
        pane) mapping_value="$ibudo_pane_id" ;;
        name) mapping_value="$client_name" ;;
        tty) mapping_value="$client_tty" ;;
        pane-tty) mapping_value="$pane_tty" ;;
        tmux-socket) mapping_value="$socket_path" ;;
        tmux-pid) mapping_value="$server_pid" ;;
        session) mapping_value="$session_id" ;;
        window) mapping_value="$window_id" ;;
        tmux-pane) mapping_value="$pane_id" ;;
        primary) mapping_value="$client_proof" ;;
      esac
      [ "$#" -eq 0 ] || set -- "$@" ';'
      set -- "$@" set-option -gq "@ibudo-tmux-client-$mapping_proof-$mapping_suffix" "$mapping_value"
    done
    set -- "$@" ';' set-option -gq "@ibudo-tmux-client-$mapping_proof-epoch" "$published_epoch"
    if [ "$mapping_slot" = pane ]; then
      set -- "$@" ';' set-option -gq "@ibudo-tmux-pane-$mapping_proof-client" "$client_proof"
    fi
  done
  tmux "$@"
  attempts=0
  while [ "$attempts" -lt 100 ]; do
    [ "$(option_get "@ibudo-tmux-client-$client_proof-epoch")" = "$published_epoch" ] && return 0
    attempts=$((attempts + 1))
    sleep 0.01
  done
  return 1
}

acknowledge_client_mapping() {
  tmux set-option -gq "@ibudo-tmux-client-$client_proof-registered-epoch" "$published_epoch" \; \
    set-option -gu "@ibudo-tmux-client-$client_proof-commit-pending"
  attempts=0
  while [ "$attempts" -lt 100 ]; do
    [ "$(option_get "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$published_epoch" ] &&
      [ -z "$(option_get "@ibudo-tmux-client-$client_proof-commit-pending")" ] && return 0
    attempts=$((attempts + 1))
    sleep 0.01
  done
  return 1
}

unset_mapping_options() {
  prefix="$1"
  unset_options \
    "$prefix-socket" "$prefix-app-boot" "$prefix-workspace" "$prefix-workspace-tab" \
    "$prefix-pane" "$prefix-name" "$prefix-tty" "$prefix-pane-tty" "$prefix-tmux-socket" \
    "$prefix-tmux-pid" "$prefix-session" "$prefix-window" "$prefix-tmux-pane" \
    "$prefix-primary" "$prefix-epoch"
}

clear_committed_mapping_backup() {
  unset_mapping_options "@ibudo-tmux-commit-backup-$client_proof"
}

unset_mapping_for_proof() {
  proof="$1"
  [ -n "$proof" ] || return 0
  [ "$proof" != "$client_proof" ] || return 0
  [ "$(option_get "@ibudo-tmux-client-$proof-primary")" = "$client_proof" ] || return 0
  unset_mapping_options "@ibudo-tmux-client-$proof"
}

refresh_client_mapping() {
  published_epoch="$1"
  current_tty_proof=""
  current_pane_proof=""
  previous_tty_proof=""
  previous_pane_proof=""
  [ -n "$client_tty" ] && current_tty_proof="$(hash_value "$socket_path|$server_pid|tty:$client_tty")"
  [ -n "$pane_id" ] && current_pane_proof="$(hash_value "$socket_path|$server_pid|pane:$pane_id")"
  [ -n "$stored_client_tty" ] && previous_tty_proof="$(hash_value "$stored_socket_path|$stored_server_pid|tty:$stored_client_tty")"
  [ -n "$stored_pane_id" ] && previous_pane_proof="$(hash_value "$stored_socket_path|$stored_server_pid|pane:$stored_pane_id")"

  append_client "$client_proof"
  commit_client_mapping "$current_tty_proof" "$current_pane_proof"

  [ "$previous_tty_proof" = "$current_tty_proof" ] || unset_mapping_for_proof "$previous_tty_proof"
  if [ "$previous_pane_proof" != "$current_pane_proof" ]; then
    [ -n "$previous_pane_proof" ] && option_unset "@ibudo-tmux-pane-$previous_pane_proof-client"
    unset_mapping_for_proof "$previous_pane_proof"
  fi
}

enabled="$(option_get "@ibudo-tmux-enabled")"
[ "$enabled" = "on" ] || exit 0
"$plugin_root/ibudo.tmux" __remote >/dev/null 2>&1 || true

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
client_name="$(first_bounded "${IBUDO_TMUX_CLIENT_NAME:-}" "$hook_client" || true)"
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
if [ "$hook_scope" = client ] && [ -n "$client_name" ]; then
  refresh_client_route "$client_name"
fi
if [ "$action" = "register" ] && [ "$hook_scope" = "client" ] && [ "${IBUDO_TMUX_NEW_ATTACH:-}" = 1 ]; then
  "$plugin_root/ibudo.tmux" __seed "$client_name" process >/dev/null 2>&1 || true
fi
if [ -n "$requested_proof" ]; then
  client_proof="$(mapped_proof "$requested_proof")" || exit 0
else
  client_proof="$(resolve_client_proof)" || {
  try_auto_bootstrap_seed || exit 0
  client_proof="$(resolve_client_proof)" || exit 0
  }
fi
observed_epoch="$(option_get "@ibudo-tmux-client-$client_proof-epoch")"
registered_epoch="$(option_get "@ibudo-tmux-client-$client_proof-registered-epoch")"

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
if [ "${IBUDO_TMUX_RECOVERY:-}" = 1 ]; then
  ibudo_socket="$(first_bounded "${IBUDO_TMUX_RECOVERY_SOCKET_PATH:-}" || true)"
  app_boot_id="$(first_bounded "${IBUDO_TMUX_RECOVERY_APP_BOOT_ID:-}" || true)"
  workspace_id="$(first_bounded "${IBUDO_TMUX_RECOVERY_WORKSPACE_ID:-}" || true)"
  workspace_tab_id="$(first_bounded "${IBUDO_TMUX_RECOVERY_WORKSPACE_TAB_ID:-}" || true)"
  ibudo_pane_id="$(first_bounded "${IBUDO_TMUX_RECOVERY_PANE_ID:-}" || true)"
fi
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
  case "$hook_scope" in
    pane|window|session)
      refresh_client_route "$stored_client_name"
      ;;
  esac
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

if [ "$queue_mode" = 1 ]; then
  [ -n "$observed_epoch" ] || exit 0
  queue_sync || true
  exit 0
fi

acquire_mapping_lock "$client_proof" || exit 0
acquire_runtime_lock || exit 0
[ "$(option_get "@ibudo-tmux-runtime-state")" != inactive ] || exit 0
[ "$(option_get "@ibudo-tmux-enabled")" = on ] || exit 0
current_epoch="$(option_get "@ibudo-tmux-client-$client_proof-epoch")"
base_epoch="$current_epoch"
[ "$observed_epoch" = "$current_epoch" ] || {
  record_result stale-epoch
  [ "$action" != update ] || [ "$queued_update" != 1 ] || queue_current_update "$current_epoch"
  exit 0
}
if [ -n "$requested_epoch" ] && [ "$requested_epoch" != "$current_epoch" ]; then
  record_result stale-epoch
  [ "$action" != update ] || [ "$queued_update" != 1 ] || queue_current_update "$current_epoch"
  exit 0
fi
published_epoch="$current_epoch"
if [ "$action" != "unregister" ]; then
  backup_committed_mapping
  refresh_client_route "$stored_client_name"
  published_epoch="$(new_epoch "$client_proof")"
fi
[ -n "$published_epoch" ] || {
  record_result missing-epoch
  exit 0
}
[ "$action" = unregister ] || {
  option_set "@ibudo-tmux-client-$client_proof-commit-pending" "$published_epoch"
  refresh_client_mapping "$published_epoch"
  base_epoch="$published_epoch"
}
release_runtime_lock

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
IBUDO_TMUX_PANE_ID="$pane_id" \
IBUDO_TMUX_CLIENT_NAME="$client_name" \
IBUDO_TMUX_CLIENT_TTY="$client_tty" \
IBUDO_TMUX_PANE_TTY="$pane_tty" \
IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
IBUDO_TMUX_INSTANCE_ID= \
IBUDO_TMUX_RECOVERY="${IBUDO_TMUX_RECOVERY:-}" \
IBUDO_TMUX_RECOVERY_REASON="${IBUDO_TMUX_RECOVERY_REASON:-}" \
IBUDO_TMUX_RECOVERY_ATTEMPT="${IBUDO_TMUX_RECOVERY_ATTEMPT:-}" \
IBUDO_TMUX_RECOVERY_BINDING_EPOCH="${IBUDO_TMUX_BINDING_EPOCH:-}" \
IBUDO_TMUX_RECOVERY_WAS_SUSPENDED="${IBUDO_TMUX_RECOVERY_WAS_SUSPENDED:-}" \
IBUDO_TMUX_STATUS_FILE="$status_file" \
"$(option_get "@ibudo-tmux-helper")" "$action" >/dev/null 2>&1 &
helper_pid=$!
helper_started=1
wait "$helper_pid" 2>/dev/null || true
helper_pid=""

status="$(cat "$status_file" 2>/dev/null || true)"
rm -f "$status_file"
status_file=""
acquire_runtime_lock || exit 0
[ "$(option_get "@ibudo-tmux-runtime-state")" != inactive ] || {
  record_result stale-runtime
  exit 0
}
[ "$(option_get "@ibudo-tmux-enabled")" = on ] || {
  record_result stale-runtime
  exit 0
}
[ "$published_epoch" = "$(option_get "@ibudo-tmux-client-$client_proof-epoch")" ] || {
  record_result stale-epoch
  exit 0
}
if [ "${IBUDO_TMUX_RECOVERY:-}" = "1" ]; then
  case "$status" in
    ok:/*)
      ibudo_socket="${status#ok:}"
      refresh_client_mapping "$published_epoch"
      status=ok
      ;;
  esac
  record_result "$status:$published_epoch"
else
  record_result "$status"
fi
if [ "$status" = "ok" ]; then
  [ "$action" = "unregister" ] && exit 0
  acknowledge_client_mapping
  clear_committed_mapping_backup
  option_set "@ibudo-tmux-heartbeat-failures-$client_proof" "0"
  option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"
  if [ "${IBUDO_TMUX_RECOVERY:-}" != "1" ]; then
    "$plugin_root/scripts/recovery.sh" cancel "$client_proof" "$published_epoch" >/dev/null 2>&1 || true
    "$plugin_root/scripts/heartbeat.sh" schedule "$client_proof" "$published_epoch" >/dev/null 2>&1 || true
  fi
else
  option_set "@ibudo-tmux-heartbeat-active-$client_proof" "off"
  option_unset "@ibudo-tmux-heartbeat-lease-$client_proof"
  option_unset "@ibudo-tmux-heartbeat-epoch-$client_proof"
  if [ "$action" != unregister ] && [ "${IBUDO_TMUX_RECOVERY:-}" != "1" ]; then
    "$plugin_root/scripts/recovery.sh" wake "$client_proof" "$published_epoch" >/dev/null 2>&1 || true
  fi
fi
sync_complete=1

exit 0
