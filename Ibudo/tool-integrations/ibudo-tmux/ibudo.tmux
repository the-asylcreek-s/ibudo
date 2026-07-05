#!/bin/sh

set -eu

plugin_root="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"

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

option_default() {
  [ -n "$(option_get "$1")" ] || option_set "$1" "$2"
}

hash_value() {
  printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
}

format_available() {
  output="$(tmux display-message -vp "#{$1}" 2>/dev/null || true)"
  printf '%s\n' "$output" | grep -F "format '$1' not found" >/dev/null 2>&1 && return 1
  printf '%s\n' "$output" | grep -F "format '$1' found:" >/dev/null 2>&1
}

client_format_available() {
  client="$(tmux list-clients -F '#{client_name}' 2>/dev/null | sed -n '1p')"
  [ -n "$client" ] || return 1
  output="$(tmux display-message -vp -c "$client" "#{$1}" 2>/dev/null || true)"
  printf '%s\n' "$output" | grep -F "format '$1' not found" >/dev/null 2>&1 && return 1
  printf '%s\n' "$output" | grep -F "format '$1' found:" >/dev/null 2>&1
}

hook_format_available() {
  client="$(tmux list-clients -F '#{client_name}' 2>/dev/null | sed -n '1p')"
  [ -n "$client" ] || return 1
  output="$(tmux display-message -vp -c "$client" "#{$1}" 2>/dev/null || true)"
  printf '%s\n' "$output" | grep -F "found #{}: $1" >/dev/null 2>&1
}

client_formats_probeable() {
  client="$(tmux list-clients -F '#{client_name}' 2>/dev/null | sed -n '1p')"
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
  printf '%s' "IBUDO_TMUX_HOOK_SCOPE=$scope IBUDO_TMUX_HOOK_CLIENT=#{q:hook_client} IBUDO_TMUX_HOOK_SESSION=#{q:hook_session} IBUDO_TMUX_HOOK_WINDOW=#{q:hook_window} IBUDO_TMUX_HOOK_PANE=#{q:hook_pane} IBUDO_TMUX_SOCKET_PATH=#{q:socket_path} IBUDO_TMUX_SERVER_PID=#{q:pid} IBUDO_TMUX_CLIENT_NAME=#{q:client_name} IBUDO_TMUX_CLIENT_TTY=#{q:client_tty} IBUDO_TMUX_SESSION_ID=#{q:session_id} IBUDO_TMUX_WINDOW_ID=#{q:window_id} IBUDO_TMUX_PANE_ID=#{q:pane_id} IBUDO_TMUX_PANE_TTY=#{q:pane_tty}"
}

hook_command() {
  script="$1"
  scope="$2"
  action="${3:-}"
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
  for format in socket_path pid session_id window_id pane_id pane_tty; do
    format_available "$format" || return 1
  done
  client_formats_probeable || return 1
  tmux run-shell -b true >/dev/null 2>&1 || return 1
  tmux run-shell -b -d 0 true >/dev/null 2>&1 || return 1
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

install_hooks() {
  base="$(option_get "@ibudo-tmux-hook-index-base")"
  case "$base" in
    ''|*[!0-9]*) base=7700 ;;
  esac
  hook_range_available_at_base "$base" || return 1
  uninstall_hooks
  sync="$plugin_root/scripts/sync.sh"
  heartbeat="$plugin_root/scripts/heartbeat.sh"
  unregister="$plugin_root/scripts/unregister.sh"

  tmux set-hook -g "client-attached[$base]" "run-shell -b \"$(hook_command "$sync" client register)\""
  tmux set-hook -g "client-active[$((base + 1))]" "run-shell -b \"$(hook_command "$sync" client update)\""
  tmux set-hook -g "client-session-changed[$((base + 2))]" "run-shell -b \"$(hook_command "$sync" client update)\""
  tmux set-hook -g "client-detached[$((base + 3))]" "run-shell -b \"$(hook_command "$unregister" client)\""
  tmux set-hook -g "session-window-changed[$((base + 4))]" "run-shell -b \"$(hook_command "$sync" window update)\""
  tmux set-hook -g "session-closed[$((base + 5))]" "run-shell -b \"$(hook_command "$unregister" session)\""
  tmux set-hook -g "window-unlinked[$((base + 6))]" "run-shell -b \"$(hook_command "$unregister" window)\""
  tmux set-hook -gw "window-pane-changed[$((base + 7))]" "run-shell -b \"$(hook_command "$sync" pane update)\""
  tmux set-hook -gw "pane-exited[$((base + 8))]" "run-shell -b \"$(hook_command "$unregister" pane)\""
  tmux set-hook -gw "pane-died[$((base + 9))]" "run-shell -b \"$(hook_command "$unregister" pane)\""

  clients="$(option_get "@ibudo-tmux-clients")"
  old_ifs="$IFS"
  IFS=,
  for client_proof in $clients; do
    [ -n "$client_proof" ] || continue
    "$heartbeat" schedule "$client_proof" >/dev/null 2>&1 || true
  done
  IFS="$old_ifs"
  option_set "@ibudo-tmux-installed-hook-index-base" "$base"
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

bootstrap() {
  enabled="$(option_get "@ibudo-tmux-enabled")"
  [ -n "$enabled" ] || enabled="on"
  [ "$enabled" = "on" ] || exit 0
  base="$(normalized_hook_base "$(option_get "@ibudo-tmux-hook-index-base")")"
  if ! hook_range_available_at_base "$base"; then
    option_set "@ibudo-tmux-diagnostic" "hook-index-conflict"
    exit 0
  fi
  if ! probe_surface; then
    option_set "@ibudo-tmux-diagnostic" "unsupported-tmux-surface"
    exit 0
  fi
  ibudo_socket="$(bounded_env "${IBUDO_SOCKET_PATH:-}")" || exit 0
  app_boot_id="$(bounded_env "${IBUDO_APP_BOOT_ID:-}")" || exit 0
  workspace_id="$(bounded_env "${IBUDO_WORKSPACE_ID:-}")" || exit 0
  workspace_tab_id="$(bounded_env "${IBUDO_WORKSPACE_TAB_ID:-}")" || exit 0
  ibudo_pane_id="$(bounded_env "${IBUDO_PANE_ID:-}")" || exit 0

  socket_path="$(tmux_get '#{socket_path}')"
  server_pid="$(tmux_get '#{pid}')"
  client_name="$(tmux_get '#{client_name}')"
  [ -n "$client_name" ] || client_name="$(tmux_get '#{hook_client}')"
  client_tty="$(tmux_get '#{client_tty}')"
  [ -n "$client_tty" ] || client_tty="${TTY:-}"
  [ -n "$client_tty" ] || client_tty="$(tty 2>/dev/null || true)"
  session_id="$(tmux_get '#{session_id}')"
  window_id="$(tmux_get '#{window_id}')"
  pane_id="$(tmux_get '#{pane_id}')"
  pane_tty="$(tmux_get '#{pane_tty}')"
  [ -n "$client_name" ] || client_name="$client_tty"
  [ -n "$client_name" ] || exit 0
  [ -n "$socket_path" ] || exit 0
  [ -n "$server_pid" ] || exit 0
  [ -n "$session_id" ] || exit 0
  [ -n "$window_id" ] || exit 0
  [ -n "$pane_id" ] || exit 0
  [ -n "$pane_tty" ] || exit 0

  client_proof="$(hash_value "$socket_path|$server_pid|client:$client_name")"
  tty_proof=""
  [ -n "$client_tty" ] && tty_proof="$(hash_value "$socket_path|$server_pid|tty:$client_tty")"
  pane_proof="$(hash_value "$socket_path|$server_pid|pane:$pane_id")"

  store_client_mapping "$client_proof" "$client_proof"
  [ -n "$tty_proof" ] && store_client_mapping "$tty_proof" "$client_proof"
  store_client_mapping "$pane_proof" "$client_proof"
  option_set "@ibudo-tmux-pane-$pane_proof-client" "$client_proof"
  append_client "$client_proof"

  IBUDO_TMUX_CLIENT_PROOF="$client_proof" "$plugin_root/scripts/sync.sh" register >/dev/null 2>&1 || true
}

option_default "@ibudo-tmux-enabled" "on"
option_default "@ibudo-tmux-heartbeat-seconds" "10"
option_default "@ibudo-tmux-hook-index-base" "7700"
option_default "@ibudo-tmux-helper" "$plugin_root/bin/ibudo-tmux"

case "${1:-load}" in
  bootstrap)
    bootstrap
    ;;
  load|*)
    enabled="$(option_get "@ibudo-tmux-enabled")"
    [ -n "$enabled" ] || enabled="on"
    if [ "$enabled" != "on" ]; then
      uninstall_hooks
      option_unset "@ibudo-tmux-installed-hook-index-base"
      option_set "@ibudo-tmux-diagnostic" "disabled"
      option_set "@ibudo-tmux-load-complete" "$(load_marker disabled)"
      exit 0
    fi
    base="$(normalized_hook_base "$(option_get "@ibudo-tmux-hook-index-base")")"
    if ! hook_range_available_at_base "$base"; then
      option_set "@ibudo-tmux-diagnostic" "hook-index-conflict"
      option_set "@ibudo-tmux-load-complete" "$(load_marker conflict)"
      exit 0
    fi
    if probe_surface; then
      if install_hooks; then
        option_set "@ibudo-tmux-diagnostic" "supported"
        option_set "@ibudo-tmux-load-complete" "$(load_marker complete)"
      else
        option_set "@ibudo-tmux-diagnostic" "hook-index-conflict"
        option_set "@ibudo-tmux-load-complete" "$(load_marker conflict)"
        exit 0
      fi
    else
      option_set "@ibudo-tmux-diagnostic" "unsupported-tmux-surface"
      option_set "@ibudo-tmux-load-complete" "$(load_marker unsupported)"
      exit 0
    fi
    ;;
esac

exit 0
