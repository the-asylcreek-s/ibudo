#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
mode="${1:-run}"
requested_proof="${2:-${IBUDO_TMUX_CLIENT_PROOF:-}}"
requested_epoch="${3:-${IBUDO_TMUX_BINDING_EPOCH:-}}"
mapping_lock=""
mapping_lock_acquiring=0
mapping_lock_signal_status=""

release_mapping_lock() {
  [ -n "$mapping_lock" ] || return 0
  tmux wait-for -U "$mapping_lock" 2>/dev/null || true
  mapping_lock=""
}

acquire_mapping_lock() {
  lock_name="$1"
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

handle_signal() {
  signal_status="$1"
  if [ "$mapping_lock_acquiring" = 1 ]; then
    mapping_lock_signal_status="$signal_status"
    return 0
  fi
  exit "$signal_status"
}

trap release_mapping_lock EXIT
trap 'handle_signal 129' HUP
trap 'handle_signal 130' INT
trap 'handle_signal 143' TERM

tmux_get() {
  tmux display-message -p "$1" 2>/dev/null || true
}

option_get() {
  tmux show-options -gqv "$1" 2>/dev/null || true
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
  case "$value" in
    *[[:cntrl:]]*) return 1 ;;
  esac
  printf '%s' "$value"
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

append_client_proof() {
  proof="$(mapped_proof "$1" || true)"
  [ -n "$proof" ] || return 0
  case "
$client_proofs
" in
    *"
$proof
"*) ;;
    *) client_proofs="$client_proofs$proof
" ;;
  esac
}

append_pane_proof() {
  target_pane="$1"
  [ -n "$target_pane" ] || return 0
  [ -n "$socket_path" ] || return 0
  [ -n "$server_pid" ] || return 0
  target_pane_proof="$(hash_value "$socket_path|$server_pid|pane:$target_pane")"
  append_client_proof "$(option_get "@ibudo-tmux-pane-$target_pane_proof-client")"
  append_client_proof "$target_pane_proof"
}

append_client_or_tty_proof() {
  target_client="$1"
  [ -n "$target_client" ] || return 0
  append_client_proof "$(hash_value "$socket_path|$server_pid|client:$target_client")"
  append_client_proof "$(hash_value "$socket_path|$server_pid|tty:$target_client")"
}

append_only_detached_client_proof() {
  detached_proof=""
  detached_count=0
  primary_proofs="$(option_get @ibudo-tmux-clients | tr ',' ' ')"
  [ -n "$primary_proofs" ] || primary_proofs="$(tmux show-options -g 2>/dev/null |
    awk '
      $1 ~ /^@ibudo-tmux-client-/ && $1 ~ /-primary$/ {
        key = $1
        sub(/^@ibudo-tmux-client-/, "", key)
        sub(/-primary$/, "", key)
        if ($2 == key) print key
      }
    ')"
  for proof in $primary_proofs; do
    [ -n "$proof" ] || continue
    stored_name="$(option_get "@ibudo-tmux-client-$proof-name")"
    [ -n "$stored_name" ] || continue
    tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}' 2>/dev/null | grep -Fx "$stored_name" >/dev/null && continue
    detached_proof="$proof"
    detached_count=$((detached_count + 1))
  done
  if [ "$detached_count" -eq 1 ]; then
    append_client_proof "$detached_proof"
  fi
  return 0
}

append_stored_target_proofs() {
  suffix="$1"
  target_value="$2"
  [ -n "$target_value" ] || return 0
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
    append_client_proof "$proof"
  done
}

unregister_client() {
  client_proof="$1"
  [ -n "$client_proof" ] || return 0
  observed_epoch="$requested_epoch"
  if [ "$mode" = queue ]; then
    lock="ibudo-tmux-mapping-$client_proof"
    acquire_mapping_lock "$lock" || return 0
    [ -n "$observed_epoch" ] || observed_epoch="$(option_get "@ibudo-tmux-client-$client_proof-epoch")"
    [ -n "$observed_epoch" ] || {
      release_mapping_lock
      return 0
    }
    command="$(shell_join "$plugin_root/scripts/unregister.sh" run "$client_proof" "$observed_epoch")"
    tmux run-shell -b "$command" >/dev/null 2>&1 || true
    release_mapping_lock
    return 0
  fi
  [ -n "$observed_epoch" ] || observed_epoch="$(option_get "@ibudo-tmux-client-$client_proof-epoch")"
  [ -n "$observed_epoch" ] || return 0
  IBUDO_TMUX_BINDING_EPOCH="$observed_epoch" \
  IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
  "$plugin_root/scripts/sync.sh" unregister "$client_proof" "$observed_epoch" >/dev/null 2>&1 || true

  lock="ibudo-tmux-mapping-$client_proof"
  acquire_mapping_lock "$lock" || return 0
  if [ "$observed_epoch" != "$(option_get "@ibudo-tmux-client-$client_proof-epoch")" ]; then
    release_mapping_lock
    return 0
  fi
  "$plugin_root/scripts/recovery.sh" cancel "$client_proof" "$observed_epoch" >/dev/null 2>&1 || true

  proofs="$(tmux show-options -g 2>/dev/null |
    awk -v primary="$client_proof" '
      $1 ~ /^@ibudo-tmux-client-/ && $1 ~ /-primary$/ && $2 == primary {
        key = $1
        sub(/^@ibudo-tmux-client-/, "", key)
        sub(/-primary$/, "", key)
        print key
      }
    ')"
  case "$proofs" in
    *"$client_proof"*) ;;
    *) proofs="$client_proof
$proofs" ;;
  esac

  for proof in $proofs; do
    [ -n "$proof" ] || continue
    for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch registered-epoch; do
      option_unset "@ibudo-tmux-client-$proof-$suffix"
    done
    for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch; do
      option_unset "@ibudo-tmux-commit-backup-$proof-$suffix"
    done
    option_unset "@ibudo-tmux-client-$proof-commit-pending"
    option_unset "@ibudo-tmux-heartbeat-active-$proof"
    option_unset "@ibudo-tmux-heartbeat-failures-$proof"
    option_unset "@ibudo-tmux-heartbeat-lease-$proof"
    option_unset "@ibudo-tmux-heartbeat-epoch-$proof"
    option_unset "@ibudo-tmux-recovery-active-$proof"
    option_unset "@ibudo-tmux-recovery-lease-$proof"
    option_unset "@ibudo-tmux-recovery-epoch-$proof"
    option_unset "@ibudo-tmux-recovery-state-$proof"
    option_unset "@ibudo-tmux-recovery-next-delay-$proof"
  done

  tmux show-options -g 2>/dev/null |
    awk -v primary="$client_proof" '$1 ~ /^@ibudo-tmux-pane-/ && $2 == primary { print $1 }' |
    while IFS= read -r pane_option; do
      [ -n "$pane_option" ] || continue
      option_unset "$pane_option"
    done

  clients="$(option_get "@ibudo-tmux-clients")"
  new_clients=""
  old_ifs="$IFS"
  IFS=,
  for proof in $clients; do
    [ "$proof" = "$client_proof" ] && continue
    [ -n "$proof" ] || continue
    if [ -n "$new_clients" ]; then
      new_clients="$new_clients,$proof"
    else
      new_clients="$proof"
    fi
  done
  IFS="$old_ifs"
  if [ -n "$new_clients" ]; then
    tmux set-option -gq @ibudo-tmux-clients "$new_clients" 2>/dev/null || true
  else
    option_unset @ibudo-tmux-clients
  fi
  release_mapping_lock
}

[ "$(option_get "@ibudo-tmux-enabled")" = "on" ] || exit 0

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
client_name="$(first_bounded "${IBUDO_TMUX_CLIENT_NAME:-}" || true)"
[ -n "$client_name" ] || client_name="$(tmux_get '#{client_name}')"
[ -n "$client_name" ] || client_name="$(tmux_get '#{hook_client}')"
client_tty="$(first_bounded "${IBUDO_TMUX_CLIENT_TTY:-}" || true)"
[ -n "$client_tty" ] || client_tty="$(tmux_get '#{client_tty}')"
pane_id="$(first_bounded "${IBUDO_TMUX_PANE_ID:-}" || true)"
[ -n "$pane_id" ] || pane_id="$(tmux_get '#{pane_id}')"

client_proofs=""
if [ -n "$requested_proof" ]; then
  append_client_proof "$requested_proof"
else
  case "$hook_scope" in
    client)
      append_client_or_tty_proof "$hook_client"
      if [ -z "$client_proofs" ]; then
        append_only_detached_client_proof
      fi
      ;;
    pane)
      append_pane_proof "$hook_pane_id"
      ;;
    window)
      append_stored_target_proofs window "$hook_window_id"
      append_pane_proof "$hook_pane_id"
      ;;
    session)
      append_stored_target_proofs session "$hook_session_id"
      append_stored_target_proofs window "$hook_window_id"
      append_pane_proof "$hook_pane_id"
      ;;
    *)
      append_client_or_tty_proof "$hook_client"
      append_pane_proof "$hook_pane_id"
      append_stored_target_proofs window "$hook_window_id"
      append_stored_target_proofs session "$hook_session_id"
      [ -n "$client_name" ] && append_client_proof "$(hash_value "$socket_path|$server_pid|client:$client_name")"
      [ -n "$client_tty" ] && append_client_proof "$(hash_value "$socket_path|$server_pid|tty:$client_tty")"
      append_pane_proof "$pane_id"
      ;;
  esac
fi

[ -n "$client_proofs" ] || exit 0
for proof in $client_proofs; do
  unregister_client "$proof"
done

exit 0
