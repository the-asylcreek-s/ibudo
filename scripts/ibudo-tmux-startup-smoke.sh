#!/bin/sh

set -eu

repo_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
plugin="$repo_root/Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux"
tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ibudo-tmux-startup.XXXXXX")"
server="ibudo-startup-smoke-$$"
real_tmux="$(command -v tmux)"

cleanup() {
  env -u TMUX -u TMUX_PANE "$real_tmux" -L "$server" kill-server 2>/dev/null || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

mkdir -p "$tmp_dir/bin"
cat >"$tmp_dir/bin/tmux" <<'WRAPPER'
#!/bin/sh
if [ "${1:-}" = wait-for ] && [ "${2:-}" = -L ] && [ "${3:-}" = ibudo-tmux-startup ] &&
  [ -n "${IBUDO_TEST_UNLOAD_READY:-}" ]; then
  touch "$IBUDO_TEST_UNLOAD_READY"
fi
if [ "${1:-}" = display-message ] && [ "${2:-}" = -vp ] && [ "${3:-}" = '#{session_id}' ] &&
  [ -n "${IBUDO_TEST_PROBE_HOLD:-}" ] && [ -f "$IBUDO_TEST_PROBE_HOLD" ]; then
  touch "$IBUDO_TEST_PROBE_HOLD.ready"
  attempt=0
  while [ -f "$IBUDO_TEST_PROBE_HOLD" ] && [ "$attempt" -lt 200 ]; do
    attempt=$((attempt + 1))
    sleep 0.05
  done
  [ ! -f "$IBUDO_TEST_PROBE_HOLD" ] || exit 1
fi
if [ "${1:-}" = display-message ] && [ "${2:-}" = -vp ] &&
  [ "${3:-}" = '#{session_id}' ] && [ "${IBUDO_TEST_MISSING_SESSION_FORMAT:-}" = 1 ]; then
  printf "format 'session_id' not found\n"
  exit 0
fi
exec "$IBUDO_TEST_REAL_TMUX" "$@"
WRAPPER
chmod +x "$tmp_dir/bin/tmux"
cat >"$tmp_dir/wait-for-load.sh" <<'WAIT'
#!/bin/sh
attempt=0
while [ "$attempt" -lt 200 ]; do
  [ ! -f "$1" ] || exit 0
  attempt=$((attempt + 1))
  sleep 0.05
done
exit 1
WAIT

startup_tmux() {
  env -u TMUX -u TMUX_PANE IBUDO_TEST_REAL_TMUX="$real_tmux" \
    IBUDO_TEST_PROBE_HOLD="$probe_hold" \
    IBUDO_TEST_MISSING_SESSION_FORMAT="$missing" PATH="$tmp_dir/bin:$PATH" \
    "$real_tmux" -L "$server" "$@"
}

for scenario in supported synchronous unsupported disabled disabled-after-load unloaded duplicate cancelled in-flight-unload; do
  server="ibudo-startup-smoke-$$-$scenario"
  missing=0
  probe_hold=""
  if [ "$scenario" = in-flight-unload ]; then
    probe_hold="$tmp_dir/probe-hold"
    touch "$probe_hold"
  fi
  [ "$scenario" != unsupported ] || missing=1
  prefix="IBUDO_TMUX_LOAD_MARKER='startup-$scenario' IBUDO_TEST_REAL_TMUX='$real_tmux' IBUDO_TEST_MISSING_SESSION_FORMAT=$missing PATH='$tmp_dir/bin:$PATH'"
  background=-b
  [ "$scenario" != synchronous ] || background=""
  {
    [ "$scenario" != disabled ] || printf 'set -g @ibudo-tmux-enabled off\n'
    printf 'run-shell %s "%s '\''%s'\''; tmux -L '\''%s'\'' show-options -g > '\''%s'\''; tmux -L '\''%s'\'' show-hooks -g session-created > '\''%s'\''; touch '\''%s'\''"\n' "$background" "$prefix" "$plugin" "$server" "$tmp_dir/before-session.options" "$server" "$tmp_dir/deferred-hook" "$tmp_dir/$scenario-ready"
    printf 'run-shell "sh '\''%s'\'' '\''%s'\''"\n' "$tmp_dir/wait-for-load.sh" "$tmp_dir/$scenario-ready"
    case "$scenario" in
      unloaded|cancelled) printf 'run-shell "'\''%s'\'' unload"\n' "$plugin" ;;
    esac
    if [ "$scenario" = disabled-after-load ]; then
      printf 'set -g @ibudo-tmux-enabled off\n'
      printf 'run-shell "'\''%s'\''"\n' "$plugin"
    fi
  } >"$tmp_dir/tmux.conf"
  startup_tmux -f "$tmp_dir/tmux.conf" new-session -d -s startup 'sleep 60'
  if [ "$scenario" = in-flight-unload ]; then
    sh "$tmp_dir/wait-for-load.sh" "$probe_hold.ready"
    startup_tmux run-shell "IBUDO_TEST_UNLOAD_READY='$tmp_dir/unload-ready' '$plugin' unload; touch '$tmp_dir/unload-done'" &
    unload_pid=$!
    sh "$tmp_dir/wait-for-load.sh" "$tmp_dir/unload-ready"
    [ ! -f "$tmp_dir/unload-done" ]
    rm "$probe_hold"
    wait "$unload_pid"
  fi
  expected="$scenario"
  [ "$scenario" != synchronous ] || expected=supported
  [ "$scenario" != disabled-after-load ] || expected=disabled
  [ "$scenario" != unsupported ] || expected=unsupported-tmux-surface
  [ "$scenario" != in-flight-unload ] || expected=unloaded
  [ "$scenario" != duplicate ] || expected=supported
  [ "$scenario" != cancelled ] || expected=unloaded
  attempts=0
  while [ "$attempts" -lt 100 ]; do
    diagnostic="$(startup_tmux show-options -gqv @ibudo-tmux-diagnostic)"
    [ "$diagnostic" = "$expected" ] && break
    attempts=$((attempts + 1))
    sleep 0.1
  done
  [ "$diagnostic" = "$expected" ] || {
    printf 'startup %s: expected %s, got %s\n' "$scenario" "$expected" "$diagnostic" >&2
    exit 1
  }
  startup_tmux show-hooks -g >"$tmp_dir/hooks"
  startup_tmux show-hooks -gw >>"$tmp_dir/hooks"
  if [ "$expected" = supported ]; then
    grep -F 'client-attached[7700]' "$tmp_dir/hooks" >/dev/null
    grep -F '@ibudo-tmux-diagnostic awaiting-session' "$tmp_dir/before-session.options" >/dev/null
    [ "$(startup_tmux show-options -gqv @ibudo-tmux-load-complete)" = "startup-$scenario" ]
  elif grep -F "$repo_root/Ibudo/tool-integrations/ibudo-tmux/" "$tmp_dir/hooks" >/dev/null; then
    printf 'startup %s retained plugin hooks\n' "$scenario" >&2
    exit 1
  fi
  if grep '^session-created\[' "$tmp_dir/hooks" | grep -F "$plugin" >/dev/null; then
    printf 'startup %s retained its deferred load hook\n' "$scenario" >&2
    exit 1
  fi
  if startup_tmux show-options -g | grep -E '^@ibudo-tmux-(clients |heartbeat-active-|recovery-active-)' >/dev/null; then
    printf 'headless startup %s started client activity\n' "$scenario" >&2
    exit 1
  fi
  case "$scenario" in
    duplicate|cancelled)
      deferred_command="$(ruby -rshellwords -e 'puts Shellwords.split(File.read(ARGV.fetch(0))).last' "$tmp_dir/deferred-hook")"
      startup_tmux set-option -gq @ibudo-tmux-load-complete retained-marker
      startup_tmux run-shell "$deferred_command"
      startup_tmux run-shell "$deferred_command"
      [ "$(startup_tmux show-options -gqv @ibudo-tmux-load-complete)" = retained-marker ] || {
        printf 'startup %s: delivered deferred job ran again\n' "$scenario" >&2
        exit 1
      }
      if [ "$scenario" = cancelled ]; then
        [ "$(startup_tmux show-options -gqv @ibudo-tmux-runtime-state)" = inactive ]
        [ "$(startup_tmux show-options -gqv @ibudo-tmux-diagnostic)" = unloaded ]
        if startup_tmux show-hooks -g | grep -F "$plugin" >/dev/null; then
          printf 'cancelled deferred job restored hooks\n' >&2
          exit 1
        fi
      fi
      ;;
  esac
  startup_tmux kill-server
  printf 'tmux startup %s passed\n' "$scenario"
done
