#!/bin/sh

set -eu

repo_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
plugin_root="$repo_root/Ibudo/tool-integrations/ibudo-tmux"
compat_helper="$plugin_root/ibudo-tmux"
helper="$plugin_root/bin/ibudo-tmux"
plugin="$plugin_root/ibudo.tmux"
sync_script="$plugin_root/scripts/sync.sh"
heartbeat_script="$plugin_root/scripts/heartbeat.sh"
unregister_script="$plugin_root/scripts/unregister.sh"
tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/ibudo-tmux-smoke.XXXXXX")"
socket_path="$tmp_dir/control.sock"
capture_path="$tmp_dir/requests.jsonl"
tmux_socket="ibudo-plugin-smoke-$$"

assert_executable() {
  [ -x "$1" ] || {
    printf 'expected executable: %s\n' "$1" >&2
    exit 1
  }
}

smoke_tmux() {
  tmux -f /dev/null -L "$tmux_socket" "$@"
}

wait_for_socket() {
  deadline=$((SECONDS + 5))
  while [ "$SECONDS" -le "$deadline" ]; do
    [ -S "$socket_path" ] && return 0
    sleep 0.01
  done
  printf 'expected local-control socket: %s\n' "$socket_path" >&2
  exit 1
}

cleanup() {
  if [ "${tmux_client_pid:-}" ]; then
    kill "$tmux_client_pid" 2>/dev/null || true
    wait "$tmux_client_pid" 2>/dev/null || true
  fi
  if [ "${tmux_client_pid_two:-}" ]; then
    kill "$tmux_client_pid_two" 2>/dev/null || true
    wait "$tmux_client_pid_two" 2>/dev/null || true
  fi
  if [ "${tmux_client_pid_three:-}" ]; then
    kill "$tmux_client_pid_three" 2>/dev/null || true
    wait "$tmux_client_pid_three" 2>/dev/null || true
  fi
  if [ "${tmux_client_pid_auto_pair:-}" ]; then
    kill "$tmux_client_pid_auto_pair" 2>/dev/null || true
    wait "$tmux_client_pid_auto_pair" 2>/dev/null || true
  fi
  if [ "${tmux_client_pid_headless_ibudo:-}" ]; then
    kill "$tmux_client_pid_headless_ibudo" 2>/dev/null || true
    wait "$tmux_client_pid_headless_ibudo" 2>/dev/null || true
  fi
  smoke_tmux kill-server 2>/dev/null || true
  if [ "${server_pid:-}" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  if [ "${hung_server_pid:-}" ]; then
    kill "$hung_server_pid" 2>/dev/null || true
    wait "$hung_server_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp_dir"
}

trap cleanup EXIT
mkdir -p "$tmp_dir"

assert_executable "$plugin"
assert_executable "$helper"
assert_executable "$compat_helper"
assert_executable "$sync_script"
assert_executable "$heartbeat_script"
assert_executable "$unregister_script"
ruby -c "$helper" >/dev/null
sh -n "$sync_script"
sh -n "$heartbeat_script"
sh -n "$unregister_script"

ruby -rsocket -rjson -rtimeout -e '
  socket_path = ARGV.fetch(0)
  capture_path = ARGV.fetch(1)
  File.unlink(socket_path) if File.exist?(socket_path)
  server = UNIXServer.new(socket_path)
  File.write(capture_path, "")
  begin
    loop do
      client = Timeout.timeout(30) { server.accept }
      body = client.read
      request = JSON.parse(body)
      File.open(capture_path, "a") { |file| file.puts(JSON.generate(request)) }
      response = if request.dig("intent", "kind") == "context.current"
        { "ok" => true, "schema_version" => 1, "request_id" => request["request_id"], "data" => { "context_generation" => 7 } }
      else
        { "ok" => true, "schema_version" => 1, "request_id" => request["request_id"], "data" => {} }
      end
      client.write(JSON.generate(response))
      client.close
    end
  rescue Timeout::Error
  end
  server.close
' "$socket_path" "$capture_path" &
server_pid=$!

wait_for_socket

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
TMUX="/private/tmp/tmux-501/default,12345,0" \
TMUX_PANE="%3" \
TTY="/dev/ttys001" \
"$helper" register

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
IBUDO_TMUX_INSTANCE_ID="tmux-injected-instance" \
TMUX="/private/tmp/tmux-501/default,12345,0" \
TMUX_PANE="%3" \
TTY="/dev/ttys001" \
"$helper" register

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
TMUX="/private/tmp/tmux-501/other,54321,0" \
TMUX_PANE="%9" \
TTY="/dev/ttys009" \
"$helper" update

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
TMUX="/private/tmp/tmux-501/default,12345,0" \
TMUX_PANE="%3" \
TTY="/dev/ttys001" \
"$helper" heartbeat

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
TMUX="/private/tmp/tmux-501/default,12345,0" \
TMUX_PANE="%3" \
TTY="/dev/ttys001" \
"$helper" unregister

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
TMUX="/private/tmp/tmux-501/compat,67890,0" \
TMUX_PANE="%5" \
TTY="/dev/ttys005" \
"$compat_helper" update

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
env -u TMUX -u TMUX_PANE -u TTY "$helper" heartbeat

IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
env -u TMUX -u TMUX_PANE -u TTY "$helper" unregister

ruby -rpty -e '
  helper = ARGV.fetch(0)
  env = {
    "IBUDO_SOCKET_PATH" => ARGV.fetch(1),
    "IBUDO_APP_BOOT_ID" => "boot-smoke",
    "IBUDO_WORKSPACE_ID" => "workspace-smoke",
    "IBUDO_WORKSPACE_TAB_ID" => "tab-smoke",
    "IBUDO_PANE_ID" => "pane-smoke",
    "TMUX" => "/private/tmp/tmux-501/default,12345,0",
    "TMUX_PANE" => "%3",
    "TTY" => nil
  }
  PTY.spawn(env, helper, "register") do |reader, _writer, pid|
    begin
      reader.read
    rescue Errno::EIO
    end
    Process.wait(pid)
    exit($?.exitstatus || 1) unless $?.success?
  end
' "$helper" "$socket_path"

ruby -rjson -e '
  requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
  lifecycle = requests.reject { |request| request.dig("intent", "kind") == "context.current" }
  abort("expected 9 lifecycle requests") unless lifecycle.length == 9
  register = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.register" }
  update = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.update" }
  heartbeat = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.heartbeat" }
  unregister = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.unregister" }
  bare_heartbeat = lifecycle.reverse.find { |request| request.dig("intent", "kind") == "tool_context.tmux.heartbeat" }
  bare_unregister = lifecycle.reverse.find { |request| request.dig("intent", "kind") == "tool_context.tmux.unregister" }
  instance_ids = lifecycle.map { |request| request.dig("source", "instance_id") }
  abort("expected bounded instance ids") unless instance_ids.all? { |instance_id| instance_id && instance_id.length <= 128 }
  abort("instance id override was trusted") if instance_ids.include?("tmux-injected-instance")
  abort("expected changed update instance id") unless update.dig("source", "instance_id") != register.dig("source", "instance_id")
  abort("expected stale heartbeat instance id") unless heartbeat.dig("source", "instance_id") == register.dig("source", "instance_id")
  abort("expected stale unregister instance id") unless unregister.dig("source", "instance_id") == register.dig("source", "instance_id")
  abort("expected bare heartbeat payload") unless bare_heartbeat.dig("intent", "payload") == {}
  abort("expected bare unregister payload") unless bare_unregister.dig("intent", "payload") == {}
  abort("expected changed update tmux identity") unless update.dig("intent", "payload", "tmux_pane") == "%9"
  abort("expected changed update tty proof") unless update.dig("intent", "payload", "tty") == "/dev/ttys009"
  missing_tty = lifecycle.last.dig("intent", "payload", "tty")
  abort("expected tty fallback without TTY env") unless missing_tty && missing_tty.start_with?("/dev/")
' "$capture_path"

missing_socket="$tmp_dir/missing.sock"
IBUDO_SOCKET_PATH="$missing_socket" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
TMUX="/private/tmp/tmux-501/default,12345,0" \
TMUX_PANE="%3" \
TTY="/dev/ttys001" \
"$helper" register

hung_socket="$tmp_dir/hung.sock"
ruby -rsocket -e '
  socket_path = ARGV.fetch(0)
  File.unlink(socket_path) if File.exist?(socket_path)
  server = UNIXServer.new(socket_path)
  client = server.accept
  client.read
  sleep 10
' "$hung_socket" &
hung_server_pid=$!
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  [ -S "$hung_socket" ] && break
  sleep 0.01
done
[ -S "$hung_socket" ] || {
  printf 'expected hung local-control socket: %s\n' "$hung_socket" >&2
  exit 1
}
ruby -rtimeout -e '
  helper = ARGV.fetch(0)
  socket_path = ARGV.fetch(1)
  pid = nil
  env = {
    "IBUDO_SOCKET_PATH" => socket_path,
    "IBUDO_APP_BOOT_ID" => "boot-smoke",
    "IBUDO_WORKSPACE_ID" => "workspace-smoke",
    "IBUDO_WORKSPACE_TAB_ID" => "tab-smoke",
    "IBUDO_PANE_ID" => "pane-smoke",
    "TMUX" => "/private/tmp/tmux-501/default,12345,0",
    "TMUX_PANE" => "%3",
    "TTY" => "/dev/ttys001"
  }
  begin
    Timeout.timeout(5) do
      pid = spawn(env, helper, "register", out: File::NULL, err: File::NULL)
      Process.wait(pid)
      exit($?.exitstatus || 1)
    end
  rescue Timeout::Error
    Process.kill("TERM", pid) if pid
    abort("helper hung on unresponsive local-control socket")
  end
' "$helper" "$hung_socket"
kill "$hung_server_pid" 2>/dev/null || true
wait "$hung_server_pid" 2>/dev/null || true
hung_server_pid=""

request_count() {
  ruby -e 'puts File.readlines(ARGV.fetch(0), chomp: true).length' "$capture_path"
}

lifecycle_count() {
  ruby -rjson -e '
    kind = ARGV.fetch(1)
    requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
    puts requests.count { |request| request.dig("intent", "kind") == kind }
  ' "$capture_path" "$1"
}

wait_for_heartbeat_delta() {
  before="$1"
  minimum="$2"
  maximum="$3"
  deadline=$((SECONDS + 5))
  while [ "$SECONDS" -le "$deadline" ]; do
    after="$(lifecycle_count tool_context.tmux.heartbeat)"
    delta=$((after - before))
    [ "$delta" -ge "$minimum" ] && [ "$delta" -le "$maximum" ] && return 0
    [ "$delta" -gt "$maximum" ] && break
    sleep 0.1
  done
  after="$(lifecycle_count tool_context.tmux.heartbeat)"
  delta=$((after - before))
  printf 'expected %s..%s heartbeat requests, got %s\n' "$minimum" "$maximum" "$delta" >&2
  exit 1
}

wait_for_lifecycle_count() {
  kind="$1"
  minimum="$2"
  deadline=$((SECONDS + 8))
  while [ "$SECONDS" -le "$deadline" ]; do
    [ "$(lifecycle_count "$kind")" -ge "$minimum" ] && return 0
    sleep 0.1
  done
  printf 'expected at least %s requests for %s\n' "$minimum" "$kind" >&2
  exit 1
}

assert_lifecycle_after() {
  assert_before="$1"
  assert_kind="$2"
  assert_ibudo_pane="$3"
  assert_expected_tmux_pane="${4:--}"
  ruby -rjson -e '
    before = ARGV.fetch(1).to_i
    kind = ARGV.fetch(2)
    pane = "pane:#{ARGV.fetch(3)}"
    tmux_pane = ARGV.fetch(4)
    requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
    request = requests.drop(before).find { |candidate| candidate.dig("intent", "kind") == kind }
    abort("missing lifecycle #{kind} after #{before}") unless request
    abort("expected address pane #{pane}, got #{request.dig("address", "pane")}") unless request.dig("address", "pane") == pane
    instance_id = request.dig("source", "instance_id")
    abort("expected bounded instance id") unless instance_id && instance_id.bytesize <= 128
    if tmux_pane != "-"
      abort("expected tmux pane #{tmux_pane}, got #{request.dig("intent", "payload", "tmux_pane")}") unless request.dig("intent", "payload", "tmux_pane") == tmux_pane
    else
      abort("expected empty #{kind} payload") unless request.dig("intent", "payload") == {}
    end
  ' "$capture_path" "$assert_before" "$assert_kind" "$assert_ibudo_pane" "$assert_expected_tmux_pane"
}

assert_lifecycle_instances_match_after() {
  assert_before="$1"
  assert_first_kind="$2"
  assert_second_kind="$3"
  assert_ibudo_pane="$4"
  ruby -rjson -e '
    before = ARGV.fetch(1).to_i
    first_kind = ARGV.fetch(2)
    second_kind = ARGV.fetch(3)
    pane = "pane:#{ARGV.fetch(4)}"
    requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }.drop(before)
    first = requests.find { |request| request.dig("intent", "kind") == first_kind && request.dig("address", "pane") == pane }
    second = requests.find { |request| request.dig("intent", "kind") == second_kind && request.dig("address", "pane") == pane }
    abort("missing lifecycle #{first_kind} after #{before}") unless first
    abort("missing lifecycle #{second_kind} after #{before}") unless second
    first_instance = first.dig("source", "instance_id")
    second_instance = second.dig("source", "instance_id")
    abort("expected #{second_kind} instance #{second_instance} to match #{first_kind} instance #{first_instance}") unless first_instance == second_instance
  ' "$capture_path" "$assert_before" "$assert_first_kind" "$assert_second_kind" "$assert_ibudo_pane"
}

wait_for_lifecycle_pane_after() {
  assert_before="$1"
  assert_kind="$2"
  assert_ibudo_pane="$3"
  deadline=$((SECONDS + 8))
  while [ "$SECONDS" -le "$deadline" ]; do
    ruby -rjson -e '
      before = ARGV.fetch(1).to_i
      kind = ARGV.fetch(2)
      pane = "pane:#{ARGV.fetch(3)}"
      requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
      exit(requests.drop(before).any? { |request| request.dig("intent", "kind") == kind && request.dig("address", "pane") == pane } ? 0 : 1)
    ' "$capture_path" "$assert_before" "$assert_kind" "$assert_ibudo_pane" && return 0
    sleep 0.1
  done
  printf 'missing lifecycle %s for %s after %s\n' "$assert_kind" "$assert_ibudo_pane" "$assert_before" >&2
  exit 1
}

wait_for_option_absent() {
  option="$1"
  deadline=$((SECONDS + 8))
  while [ "$SECONDS" -le "$deadline" ]; do
    [ -z "$(smoke_tmux show-options -gqv "$option")" ] && return 0
    sleep 0.1
  done
  printf 'expected option to be absent: %s\n' "$option" >&2
  exit 1
}

assert_client_mapping() {
  proof="$1"
  ibudo_pane="$2"
  tmux_pane_id="$3"
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-pane")" = "$ibudo_pane" ] || {
    printf 'expected client mapping %s to point at Ibudo pane %s\n' "$proof" "$ibudo_pane" >&2
    exit 1
  }
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-tmux-pane")" = "$tmux_pane_id" ] || {
    printf 'expected client mapping %s to point at tmux pane %s\n' "$proof" "$tmux_pane_id" >&2
    exit 1
  }
}

assert_client_mapping_facts() {
  proof="$1"
  ibudo_pane="$2"
  client_name="$3"
  session_id="$4"
  window_id="$5"
  tmux_pane_id="$6"
  assert_client_mapping "$proof" "$ibudo_pane" "$tmux_pane_id"
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-name")" = "$client_name" ] || {
    printf 'expected client mapping %s to keep client %s\n' "$proof" "$client_name" >&2
    exit 1
  }
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-session")" = "$session_id" ] || {
    printf 'expected client mapping %s to keep session %s\n' "$proof" "$session_id" >&2
    exit 1
  }
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-window")" = "$window_id" ] || {
    printf 'expected client mapping %s to keep window %s\n' "$proof" "$window_id" >&2
    exit 1
  }
}

assert_lifecycle_payload_after() {
  assert_before="$1"
  assert_kind="$2"
  assert_ibudo_pane="$3"
  assert_expected_tmux_pane="$4"
  ruby -rjson -e '
    before = ARGV.fetch(1).to_i
    kind = ARGV.fetch(2)
    pane = "pane:#{ARGV.fetch(3)}"
    tmux_pane = ARGV.fetch(4)
    requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }.drop(before)
    request = requests.find { |candidate| candidate.dig("intent", "kind") == kind && candidate.dig("address", "pane") == pane }
    abort("missing lifecycle #{kind} for #{pane} after #{before}") unless request
    abort("expected tmux pane #{tmux_pane}, got #{request.dig("intent", "payload", "tmux_pane")}") unless request.dig("intent", "payload", "tmux_pane") == tmux_pane
  ' "$capture_path" "$assert_before" "$assert_kind" "$assert_ibudo_pane" "$assert_expected_tmux_pane"
}

assert_client_mapping_absent() {
  proof="$1"
  leaked_options="$(smoke_tmux show-options -gq 2>/dev/null | awk -v prefix="@ibudo-tmux-client-$proof-" 'index($1, prefix) == 1 { print }')"
  [ -z "$leaked_options" ] || {
    printf 'expected no client mapping state for %s, got:\n%s\n' "$proof" "$leaked_options" >&2
    exit 1
  }
}

assert_heartbeat_delta_after_interval() {
  before="$1"
  minimum="$2"
  maximum="$3"
  seconds="$4"
  sleep "$seconds"
  after="$(lifecycle_count tool_context.tmux.heartbeat)"
  delta=$((after - before))
  [ "$delta" -ge "$minimum" ] && [ "$delta" -le "$maximum" ] && return 0
  printf 'expected %s..%s heartbeat requests after %ss, got %s\n' "$minimum" "$maximum" "$seconds" "$delta" >&2
  exit 1
}

assert_client_list_count() {
  proof="$1"
  expected="$2"
  actual="$(smoke_tmux show-options -gqv @ibudo-tmux-clients | tr ',' '\n' | awk -v proof="$proof" '$0 == proof { count += 1 } END { print count + 0 }')"
  [ "$actual" = "$expected" ] || {
    printf 'expected client proof %s to appear %s times, got %s\n' "$proof" "$expected" "$actual" >&2
    exit 1
  }
}

clear_client_mapping() {
  proof="$1"
  for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary; do
    smoke_tmux set-option -gu "@ibudo-tmux-client-$proof-$suffix" 2>/dev/null || true
  done
}

seed_client_mapping() {
  proof="$1"
  ibudo_pane="$2"
  client_name="$3"
  client_tty="$4"
  session_id="$5"
  window_id="$6"
  tmux_pane_id="$7"
  pane_tty="$8"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-socket" "$socket_path"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-app-boot" "boot-plugin"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-workspace" "workspace-plugin"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-workspace-tab" "tab-plugin"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-pane" "$ibudo_pane"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-name" "$client_name"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-tty" "$client_tty"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-pane-tty" "$pane_tty"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-tmux-socket" "$tmux_socket_path"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-tmux-pid" "$tmux_pid"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-session" "$session_id"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-window" "$window_id"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-tmux-pane" "$tmux_pane_id"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-primary" "$proof"
  pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$tmux_pane_id" | shasum -a 256 | awk '{print $1}')"
  smoke_tmux set-option -gq "@ibudo-tmux-pane-$pane_proof-client" "$proof"
}

assert_hook_once() {
  scope="$1"
  hook="$2"
  case "$scope" in
    global) output="$(smoke_tmux show-hooks -g "$hook")" ;;
    window) output="$(smoke_tmux show-hooks -gw "$hook")" ;;
  esac
  count="$(printf '%s\n' "$output" | grep -F "$plugin_root/scripts/" | wc -l | tr -d ' ')"
  [ "$count" = "1" ] || {
    printf 'expected one ibudo hook for %s, got %s\n%s\n' "$hook" "$count" "$output" >&2
    exit 1
  }
}

assert_no_ibudo_hook() {
  scope="$1"
  hook="$2"
  case "$scope" in
    global) output="$(smoke_tmux show-hooks -g "$hook")" ;;
    window) output="$(smoke_tmux show-hooks -gw "$hook")" ;;
  esac
  count="$(printf '%s\n' "$output" | grep -F "$plugin_root/scripts/" | wc -l | tr -d ' ')"
  [ "$count" = "0" ] || {
    printf 'expected no ibudo hook for %s, got %s\n%s\n' "$hook" "$count" "$output" >&2
    exit 1
  }
}

installed_hook_command() {
  scope="$1"
  hook="$2"
  case "$scope" in
    global) output="$(smoke_tmux show-hooks -g "$hook")" ;;
    window) output="$(smoke_tmux show-hooks -gw "$hook")" ;;
  esac
  printf '%s\n' "$output" | awk -v root="$plugin_root/scripts/" 'index($0, root) { sub(/^[^]]*] /, ""); print; exit }'
}

run_installed_hook() {
  scope="$1"
  hook="$2"
  proof="$3"
  pane="$4"
  expected_kind="$5"
  expected_ibudo_pane="$6"
  expected_tmux_pane="${7:--}"
  command="$(installed_hook_command "$scope" "$hook")"
  case "$command" in
    *"$sync_script"*" register"*) script="$sync_script"; action="register" ;;
    *"$sync_script"*" update"*) script="$sync_script"; action="update" ;;
    *"$unregister_script"*) script="$unregister_script"; action="" ;;
    *)
      printf 'unexpected installed command for %s: %s\n' "$hook" "$command" >&2
      exit 1
      ;;
  esac
  before_hook_count="$(request_count)"
  if [ -n "$action" ]; then
    TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$pane" IBUDO_TMUX_CLIENT_PROOF="$proof" "$script" "$action"
  else
    TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$pane" IBUDO_TMUX_CLIENT_PROOF="$proof" "$script"
  fi
  assert_lifecycle_after "$before_hook_count" "$expected_kind" "$expected_ibudo_pane" "$expected_tmux_pane"
}

run_plugin_load() {
  marker="loading-$$-$SECONDS"
  smoke_tmux set-option -gq @ibudo-tmux-diagnostic "$marker"
  smoke_tmux set-option -gq @ibudo-tmux-load-complete "pending-$marker"
  smoke_tmux run-shell -b "IBUDO_TMUX_LOAD_MARKER='$marker' '$plugin'"
  deadline=$((SECONDS + 5))
  while [ "$SECONDS" -le "$deadline" ]; do
    [ "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" = "$marker" ] && {
      diagnostic="$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)"
      [ "$diagnostic" = "supported" ] && return 0
      [ "$diagnostic" = "unsupported-tmux-surface" ] && return 0
    }
    sleep 0.1
  done
  printf 'plugin load did not complete; diagnostic=%s complete=%s\n' "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" >&2
  exit 1
}

run_plugin_load_with_ambient_client() {
  marker="ambient-$$-$SECONDS"
  ambient_client_name="$1"
  ambient_client_tty="$2"
  ambient_session="$3"
  ambient_window="$4"
  ambient_pane="$5"
  ambient_pane_tty="$6"
  smoke_tmux set-option -gq @ibudo-tmux-diagnostic "$marker"
  smoke_tmux set-option -gq @ibudo-tmux-load-complete "pending-$marker"
  smoke_tmux run-shell -b "IBUDO_TMUX_LOAD_MARKER='$marker' IBUDO_TMUX_HOOK_SCOPE=client IBUDO_TMUX_HOOK_CLIENT='$ambient_client_name' IBUDO_TMUX_HOOK_SESSION='$ambient_session' IBUDO_TMUX_HOOK_WINDOW='$ambient_window' IBUDO_TMUX_HOOK_PANE='$ambient_pane' IBUDO_TMUX_SOCKET_PATH='$tmux_socket_path' IBUDO_TMUX_SERVER_PID='$tmux_pid' IBUDO_TMUX_CLIENT_NAME='$ambient_client_name' IBUDO_TMUX_CLIENT_TTY='$ambient_client_tty' IBUDO_TMUX_SESSION_ID='$ambient_session' IBUDO_TMUX_WINDOW_ID='$ambient_window' IBUDO_TMUX_PANE_ID='$ambient_pane' IBUDO_TMUX_PANE_TTY='$ambient_pane_tty' '$plugin'"
  deadline=$((SECONDS + 5))
  while [ "$SECONDS" -le "$deadline" ]; do
    [ "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" = "$marker" ] && {
      diagnostic="$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)"
      [ "$diagnostic" = "supported" ] && return 0
      [ "$diagnostic" = "unsupported-tmux-surface" ] && return 0
    }
    sleep 0.1
  done
  printf 'ambient plugin load did not complete; diagnostic=%s complete=%s\n' "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" >&2
  exit 1
}

run_conflicting_plugin_load() {
  marker="conflict-$$-$SECONDS"
  smoke_tmux set-option -gq @ibudo-tmux-diagnostic "pending-conflict-$marker"
  smoke_tmux set-option -gq @ibudo-tmux-load-complete "pending-conflict-$marker"
  smoke_tmux run-shell -b "IBUDO_TMUX_LOAD_MARKER='$marker' '$plugin'"
  deadline=$((SECONDS + 5))
  while [ "$SECONDS" -le "$deadline" ]; do
    [ "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" = "$marker" ] && break
    sleep 0.1
  done
  [ "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" = "$marker" ] || {
    printf 'conflicting plugin load did not complete\n' >&2
    exit 1
  }
  [ "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" = "hook-index-conflict" ] || {
    printf 'expected hook-index-conflict diagnostic, got %s\n' "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" >&2
    exit 1
  }
}

run_disabled_plugin_reload() {
  marker="disabled-$$-$SECONDS"
  smoke_tmux set-option -gq @ibudo-tmux-diagnostic "pending-disabled-$marker"
  smoke_tmux set-option -gq @ibudo-tmux-load-complete "pending-disabled-$marker"
  smoke_tmux run-shell -b "IBUDO_TMUX_LOAD_MARKER='$marker' '$plugin'"
  deadline=$((SECONDS + 5))
  while [ "$SECONDS" -le "$deadline" ]; do
    [ "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" = "$marker" ] && break
    sleep 0.1
  done
  [ "$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)" = "$marker" ] || {
    printf 'disabled plugin reload did not complete\n' >&2
    exit 1
  }
  [ "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" = "disabled" ] || {
    printf 'expected disabled diagnostic, got %s\n' "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" >&2
    exit 1
  }
}

assert_overlong_load_marker_bounded() {
  marker="$(ruby -e 'print "A" * 600')"
  smoke_tmux set-option -gq @ibudo-tmux-load-complete "pending-overlong-marker"
  smoke_tmux run-shell -b "IBUDO_TMUX_LOAD_MARKER='$marker' '$plugin'"
  deadline=$((SECONDS + 5))
  while [ "$SECONDS" -le "$deadline" ]; do
    stored="$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)"
    [ "$stored" != "pending-overlong-marker" ] && break
    sleep 0.1
  done
  stored="$(smoke_tmux show-options -gqv @ibudo-tmux-load-complete)"
  [ "$stored" != "$marker" ] || {
    printf 'overlong load marker was stored unchanged\n' >&2
    exit 1
  }
  [ "$(printf '%s' "$stored" | wc -c | tr -d ' ')" -le 128 ] || {
    printf 'bounded load marker exceeded 128 bytes: %s\n' "$stored" >&2
    exit 1
  }
  case "$stored" in
    ''|*[!A-Za-z0-9._-]*)
      printf 'bounded load marker used invalid characters: %s\n' "$stored" >&2
      exit 1
      ;;
  esac
}

smoke_tmux new-session -d -s smoke 'sleep 300'
smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 1
before_headless_load_count="$(request_count)"
run_plugin_load
[ "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" = "supported" ] || {
  printf 'expected supported diagnostic for headless plugin load\n' >&2
  exit 1
}
[ "$(request_count)" = "$before_headless_load_count" ] || {
  printf 'headless plugin load synced identity before bootstrap\n' >&2
  exit 1
}
for hook in client-attached client-active client-session-changed client-detached session-window-changed session-closed window-unlinked; do
  assert_hook_once global "$hook"
done
for hook in window-pane-changed pane-exited pane-died; do
  assert_hook_once window "$hook"
done
(
  ruby -rpty -e '
    PTY.spawn("env", "-i", "TERM=xterm-256color", "PATH=#{ENV.fetch("PATH")}", "tmux", "-f", "/dev/null", "-L", ARGV.fetch(0), "attach-session", "-t", "smoke") do |reader, _writer, pid|
      Thread.new do
        begin
          reader.read
        rescue Errno::EIO
        end
      end
      sleep 300
      Process.kill("TERM", pid) rescue nil
    end
  ' "$tmux_socket"
) >/dev/null 2>&1 &
tmux_client_pid=$!
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && [ -z "$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | sed -n '1p')" ]; do
  sleep 0.1
done
[ -n "$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | sed -n '1p')" ] || {
  printf 'expected attached tmux client for format probe smoke\n' >&2
  exit 1
}
tmux_socket_path="$(smoke_tmux display-message -p '#{socket_path}')"
tmux_pid="$(smoke_tmux display-message -p '#{pid}')"
tmux_client_name="$(smoke_tmux list-clients -F '#{client_name}' | sed -n '1p')"
tmux_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$tmux_client_name" '$1 == client { print $2; exit }')"
tmux_pane_facts="$(smoke_tmux list-panes -t smoke -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' | sed -n '1p')"
tmux_session="$(printf '%s\n' "$tmux_pane_facts" | awk -F'|' '{print $1}')"
tmux_window="$(printf '%s\n' "$tmux_pane_facts" | awk -F'|' '{print $2}')"
tmux_pane="$(printf '%s\n' "$tmux_pane_facts" | awk -F'|' '{print $3}')"
tmux_pane_tty="$(printf '%s\n' "$tmux_pane_facts" | awk -F'|' '{print $4}')"
client_name_material="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$tmux_client_name")"
client_name_proof="$(printf '%s' "$client_name_material" | shasum -a 256 | awk '{print $1}')"
client_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$tmux_client_tty" | shasum -a 256 | awk '{print $1}')"
client_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$tmux_pane" | shasum -a 256 | awk '{print $1}')"

smoke_tmux set-environment -g IBUDO_SOCKET_PATH "$socket_path"
smoke_tmux set-environment -g IBUDO_APP_BOOT_ID "boot-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_ID "workspace-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_TAB_ID "tab-headless-global"
smoke_tmux set-environment -g IBUDO_PANE_ID "pane-headless-global"
headless_previous_clients="$tmp_dir/headless-previous-clients.txt"
smoke_tmux list-clients -F '#{client_name}' >"$headless_previous_clients"
headless_hook_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
headless_hook_before="$(request_count)"
(
  ruby -rpty -e '
    env = {
      "TERM" => "xterm-256color",
      "IBUDO_SOCKET_PATH" => ARGV.fetch(1),
      "IBUDO_APP_BOOT_ID" => "boot-plugin",
      "IBUDO_WORKSPACE_ID" => "workspace-plugin",
      "IBUDO_WORKSPACE_TAB_ID" => "tab-headless-process",
      "IBUDO_PANE_ID" => "pane-headless-process"
    }
    PTY.spawn(env, "tmux", "-f", "/dev/null", "-L", ARGV.fetch(0), "attach-session", "-t", "smoke") do |reader, _writer, pid|
      Thread.new do
        begin
          reader.read
        rescue Errno::EIO
        end
      end
      sleep 300
      Process.kill("TERM", pid) rescue nil
    end
  ' "$tmux_socket" "$socket_path"
) >/dev/null 2>&1 &
tmux_client_pid_headless_ibudo=$!
deadline=$((SECONDS + 5))
headless_ibudo_client_name=""
while [ "$SECONDS" -le "$deadline" ]; do
  headless_ibudo_client_name="$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fxv -f "$headless_previous_clients" | sed -n '1p' || true)"
  [ -n "$headless_ibudo_client_name" ] && break
  sleep 0.1
done
[ -n "$headless_ibudo_client_name" ] || {
  printf 'expected Ibudo-env client after headless hook install\n' >&2
  exit 1
}
headless_ibudo_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$headless_ibudo_client_name" '$1 == client { print $2; exit }')"
headless_ibudo_client_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$headless_ibudo_client_name" | shasum -a 256 | awk '{print $1}')"
headless_ibudo_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$headless_ibudo_client_tty" | shasum -a 256 | awk '{print $1}')"
headless_ibudo_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$tmux_pane" | shasum -a 256 | awk '{print $1}')"
wait_for_lifecycle_count tool_context.tmux.register "$headless_hook_expected_registers"
assert_lifecycle_after "$headless_hook_before" tool_context.tmux.register pane-headless-process "$tmux_pane"
assert_client_mapping "$headless_ibudo_client_proof" "pane-headless-process" "$tmux_pane"
assert_client_mapping_absent "$client_name_proof"
clear_client_mapping "$headless_ibudo_client_proof"
clear_client_mapping "$headless_ibudo_tty_proof"
clear_client_mapping "$headless_ibudo_pane_proof"
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$headless_ibudo_pane_proof-client" 2>/dev/null || true
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$headless_ibudo_client_proof" "off"
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$headless_ibudo_client_proof" 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_SOCKET_PATH 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_APP_BOOT_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_WORKSPACE_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_WORKSPACE_TAB_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_PANE_ID 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_SOCKET_PATH 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_APP_BOOT_ID 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_WORKSPACE_ID 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_WORKSPACE_TAB_ID 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_PANE_ID 2>/dev/null || true
smoke_tmux detach-client -t "$headless_ibudo_client_name" 2>/dev/null || true
kill "$tmux_client_pid_headless_ibudo" 2>/dev/null || true
wait "$tmux_client_pid_headless_ibudo" 2>/dev/null || true
tmux_client_pid_headless_ibudo=""
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$headless_ibudo_client_name" >/dev/null; do
  sleep 0.1
done
smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$headless_ibudo_client_name" >/dev/null && {
  printf 'headless Ibudo client stayed attached after regression smoke\n' >&2
  exit 1
}

before_load_count="$(request_count)"
run_plugin_load
assert_overlong_load_marker_bounded
[ "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" = "supported" ] || {
  printf 'expected supported diagnostic\n' >&2
  exit 1
}
[ "$(request_count)" = "$before_load_count" ] || {
  printf 'plugin load synced without Ibudo identity\n' >&2
  exit 1
}
assert_client_mapping_absent "$client_name_proof"
assert_client_mapping_absent "$client_tty_proof"
assert_client_mapping_absent "$client_pane_proof"

for hook in client-attached client-active client-session-changed client-detached session-window-changed session-closed window-unlinked; do
  assert_hook_once global "$hook"
done
for hook in window-pane-changed pane-exited pane-died; do
  assert_hook_once window "$hook"
done

smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 2
smoke_tmux set-environment -g IBUDO_SOCKET_PATH "$socket_path"
smoke_tmux set-environment -g IBUDO_APP_BOOT_ID "boot-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_ID "workspace-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_TAB_ID "tab-plugin"
smoke_tmux set-environment -g IBUDO_PANE_ID "pane-auto-load"
smoke_tmux set-option -gq update-environment "IBUDO_SOCKET_PATH IBUDO_APP_BOOT_ID IBUDO_WORKSPACE_ID IBUDO_WORKSPACE_TAB_ID IBUDO_PANE_ID"
auto_load_before="$(request_count)"
auto_load_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
run_plugin_load
assert_client_mapping "$client_name_proof" "pane-auto-load" "$tmux_pane"
assert_client_mapping "$client_tty_proof" "pane-auto-load" "$tmux_pane"
assert_client_mapping "$client_pane_proof" "pane-auto-load" "$tmux_pane"
assert_client_list_count "$client_name_proof" 1
wait_for_lifecycle_count tool_context.tmux.register "$auto_load_expected_registers"
assert_lifecycle_after "$auto_load_before" tool_context.tmux.register pane-auto-load "$tmux_pane"
heartbeat_active_before_reload="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_name_proof")"
heartbeat_lease_before_reload="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_name_proof")"
[ "$heartbeat_active_before_reload" = "on" ] || {
  printf 'auto-bootstrap did not leave one heartbeat schedule active\n' >&2
  exit 1
}
[ -n "$heartbeat_lease_before_reload" ] || {
  printf 'auto-bootstrap did not store heartbeat lease\n' >&2
  exit 1
}
run_plugin_load
run_plugin_load
assert_client_mapping "$client_name_proof" "pane-auto-load" "$tmux_pane"
assert_client_list_count "$client_name_proof" 1
heartbeat_window_before="$(lifecycle_count tool_context.tmux.heartbeat)"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_name_proof")" = "on" ] || {
  printf 'repeated plugin load did not keep heartbeat schedule active\n' >&2
  exit 1
}
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_name_proof")" ] || {
  printf 'repeated plugin load lost heartbeat lease\n' >&2
  exit 1
}
assert_heartbeat_delta_after_interval "$heartbeat_window_before" 1 3 5
smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 1

for proof in "$client_name_proof" "$client_tty_proof" "$client_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_name_proof" "off"
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_name_proof" 2>/dev/null || true
smoke_tmux set-environment -g IBUDO_PANE_ID "pane-auto-hook"
auto_hook_before="$(request_count)"
auto_hook_expected_updates=$(( $(lifecycle_count tool_context.tmux.update) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-plugin" \
IBUDO_WORKSPACE_ID="workspace-plugin" \
IBUDO_WORKSPACE_TAB_ID="tab-plugin" \
IBUDO_PANE_ID="pane-auto-hook" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$tmux_client_name" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" \
IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
IBUDO_TMUX_SESSION_ID="$tmux_session" \
IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$tmux_pane" \
IBUDO_TMUX_PANE_TTY="$tmux_pane_tty" \
"$sync_script" update
assert_client_mapping "$client_name_proof" "pane-auto-hook" "$tmux_pane"
assert_client_mapping "$client_tty_proof" "pane-auto-hook" "$tmux_pane"
assert_client_mapping "$client_pane_proof" "pane-auto-hook" "$tmux_pane"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-pane-$client_pane_proof-client")" = "$client_name_proof" ] || {
  printf 'auto hook did not store pane reverse mapping\n' >&2
  exit 1
}
assert_client_list_count "$client_name_proof" 1
wait_for_lifecycle_count tool_context.tmux.update "$auto_hook_expected_updates"
assert_lifecycle_after "$auto_hook_before" tool_context.tmux.update pane-auto-hook "$tmux_pane"

for proof in "$client_name_proof" "$client_tty_proof" "$client_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-environment -g IBUDO_SOCKET_PATH "$socket_path"
smoke_tmux set-environment -g IBUDO_APP_BOOT_ID "boot-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_ID "workspace-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_TAB_ID "tab-plugin"
smoke_tmux set-environment -g IBUDO_PANE_ID "pane-auto-global"
auto_global_before="$(request_count)"
auto_global_expected_updates=$(( $(lifecycle_count tool_context.tmux.update) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$tmux_client_name" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" \
IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
IBUDO_TMUX_SESSION_ID="$tmux_session" \
IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$tmux_pane" \
IBUDO_TMUX_PANE_TTY="$tmux_pane_tty" \
env -u IBUDO_SOCKET_PATH -u IBUDO_APP_BOOT_ID -u IBUDO_WORKSPACE_ID -u IBUDO_WORKSPACE_TAB_ID -u IBUDO_PANE_ID \
"$sync_script" update
assert_client_mapping "$client_name_proof" "pane-auto-global" "$tmux_pane"
assert_client_mapping "$client_tty_proof" "pane-auto-global" "$tmux_pane"
assert_client_mapping "$client_pane_proof" "pane-auto-global" "$tmux_pane"
assert_client_list_count "$client_name_proof" 1
wait_for_lifecycle_count tool_context.tmux.update "$auto_global_expected_updates"
assert_lifecycle_after "$auto_global_before" tool_context.tmux.update pane-auto-global "$tmux_pane"

for proof in "$client_name_proof" "$client_tty_proof" "$client_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_SOCKET_PATH 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_APP_BOOT_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_WORKSPACE_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_WORKSPACE_TAB_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_PANE_ID 2>/dev/null || true
smoke_tmux set-environment -t smoke IBUDO_SOCKET_PATH "$socket_path"
smoke_tmux set-environment -t smoke IBUDO_APP_BOOT_ID "boot-plugin"
smoke_tmux set-environment -t smoke IBUDO_WORKSPACE_ID "workspace-plugin"
smoke_tmux set-environment -t smoke IBUDO_WORKSPACE_TAB_ID "tab-session-env"
smoke_tmux set-environment -t smoke IBUDO_PANE_ID "pane-session-env"
session_env_before="$(request_count)"
session_env_expected_updates=$(( $(lifecycle_count tool_context.tmux.update) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$tmux_client_name" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" \
IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
IBUDO_TMUX_SESSION_ID="$tmux_session" \
IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$tmux_pane" \
IBUDO_TMUX_PANE_TTY="$tmux_pane_tty" \
env -u IBUDO_SOCKET_PATH -u IBUDO_APP_BOOT_ID -u IBUDO_WORKSPACE_ID -u IBUDO_WORKSPACE_TAB_ID -u IBUDO_PANE_ID -u IBUDO_TMUX_CLIENT_PID \
"$sync_script" update
assert_client_mapping "$client_name_proof" "pane-session-env" "$tmux_pane"
assert_client_mapping "$client_tty_proof" "pane-session-env" "$tmux_pane"
assert_client_mapping "$client_pane_proof" "pane-session-env" "$tmux_pane"
wait_for_lifecycle_count tool_context.tmux.update "$session_env_expected_updates"
assert_lifecycle_after "$session_env_before" tool_context.tmux.update pane-session-env "$tmux_pane"
smoke_tmux set-environment -u -t smoke IBUDO_SOCKET_PATH 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_APP_BOOT_ID 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_WORKSPACE_ID 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_WORKSPACE_TAB_ID 2>/dev/null || true
smoke_tmux set-environment -u -t smoke IBUDO_PANE_ID 2>/dev/null || true

smoke_tmux set-option -gq @ibudo-tmux-enabled off
run_disabled_plugin_reload
for hook in client-attached client-active client-session-changed client-detached session-window-changed session-closed window-unlinked; do
  assert_no_ibudo_hook global "$hook"
done
for hook in window-pane-changed pane-exited pane-died; do
  assert_no_ibudo_hook window "$hook"
done
smoke_tmux set-option -gq @ibudo-tmux-hook-index-base 7700
smoke_tmux set-option -gq @ibudo-tmux-enabled on
smoke_tmux set-hook -g 'client-attached[7700]' 'run-shell -b "printf unrelated-hook >/dev/null"'
run_conflicting_plugin_load
client_attached_hooks="$(smoke_tmux show-hooks -g client-attached)"
printf '%s\n' "$client_attached_hooks" | grep -F 'unrelated-hook' >/dev/null || {
  printf 'conflicting non-Ibudo hook was not preserved\n%s\n' "$client_attached_hooks" >&2
  exit 1
}
printf '%s\n' "$client_attached_hooks" | grep -F "$plugin_root/scripts/" >/dev/null && {
  printf 'plugin installed over conflicting hook\n%s\n' "$client_attached_hooks" >&2
  exit 1
}
smoke_tmux set-option -gq @ibudo-tmux-enabled off
run_disabled_plugin_reload
client_attached_hooks="$(smoke_tmux show-hooks -g client-attached)"
printf '%s\n' "$client_attached_hooks" | grep -F 'unrelated-hook' >/dev/null || {
  printf 'disabled cleanup removed unrelated hook\n%s\n' "$client_attached_hooks" >&2
  exit 1
}
printf '%s\n' "$client_attached_hooks" | grep -F "$plugin_root/scripts/" >/dev/null && {
  printf 'disabled cleanup left Ibudo hook with conflict\n%s\n' "$client_attached_hooks" >&2
  exit 1
}
smoke_tmux set-hook -gu 'client-attached[7700]'
smoke_tmux set-option -gq @ibudo-tmux-enabled on
run_plugin_load
for hook in client-attached client-active client-session-changed client-detached session-window-changed session-closed window-unlinked; do
  assert_hook_once global "$hook"
done
for hook in window-pane-changed pane-exited pane-died; do
  assert_hook_once window "$hook"
done

run_plugin_load
for hook in client-attached client-active client-session-changed client-detached session-window-changed session-closed window-unlinked; do
  assert_hook_once global "$hook"
done
for hook in window-pane-changed pane-exited pane-died; do
  assert_hook_once window "$hook"
done

smoke_tmux set-option -gq @ibudo-tmux-hook-index-base 8800
run_plugin_load
for hook in client-attached client-active client-session-changed client-detached session-window-changed session-closed window-unlinked; do
  assert_hook_once global "$hook"
done
for hook in window-pane-changed pane-exited pane-died; do
  assert_hook_once window "$hook"
done

for proof in "$client_name_proof" "$client_tty_proof" "$client_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_name_proof" "off"
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_name_proof" 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_SOCKET_PATH 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_APP_BOOT_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_WORKSPACE_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_WORKSPACE_TAB_ID 2>/dev/null || true
smoke_tmux set-environment -gu IBUDO_PANE_ID 2>/dev/null || true
before_no_mapping_count="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
env -u IBUDO_SOCKET_PATH -u IBUDO_APP_BOOT_ID -u IBUDO_WORKSPACE_ID -u IBUDO_WORKSPACE_TAB_ID -u IBUDO_PANE_ID \
"$sync_script" update
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
"$heartbeat_script" tick "missing-client-proof" "missing-lease"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
"$unregister_script"
[ "$(request_count)" = "$before_no_mapping_count" ] || {
  printf 'no-mapping tmux lifecycle scripts sent lifecycle requests\n' >&2
  exit 1
}

expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
TTY="$tmux_pane_tty" \
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-plugin" \
IBUDO_WORKSPACE_ID="workspace-plugin" \
IBUDO_WORKSPACE_TAB_ID="tab-plugin" \
IBUDO_PANE_ID="pane-plugin" \
"$plugin" bootstrap
wait_for_lifecycle_count tool_context.tmux.register "$expected_registers"
client_name_material="$(smoke_tmux display-message -p '#{socket_path}|#{pid}' | awk -v client="$tmux_client_name" -F'|' '{print $1 "|" $2 "|client:" client}')"
client_name_proof="$(printf '%s' "$client_name_material" | shasum -a 256 | awk '{print $1}')"
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-socket")" ] || {
  printf 'bootstrap did not store client-name proof alias\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-session")" = "$tmux_session" ] || {
  printf 'bootstrap did not store session id\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-window")" = "$tmux_window" ] || {
  printf 'bootstrap did not store window id\n' >&2
  exit 1
}

bad_bootstrap_count="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
TTY="$tmux_pane_tty" \
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-plugin" \
IBUDO_WORKSPACE_ID="workspace-plugin" \
IBUDO_WORKSPACE_TAB_ID="$(printf 'tab\nbad')" \
IBUDO_PANE_ID="pane-plugin" \
"$plugin" bootstrap
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
TTY="$tmux_pane_tty" \
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-plugin" \
IBUDO_WORKSPACE_ID="$(printf 'workspace\tbad')" \
IBUDO_WORKSPACE_TAB_ID="tab-plugin" \
IBUDO_PANE_ID="pane-plugin" \
"$plugin" bootstrap
[ "$(request_count)" = "$bad_bootstrap_count" ] || {
  printf 'bootstrap accepted control-character Ibudo identity\n' >&2
  exit 1
}

ruby -rjson -e '
  requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
  register = requests.reverse.find { |request| request.dig("intent", "kind") == "tool_context.tmux.register" }
  payload = register.dig("intent", "payload")
  allowed_keys = %w[socket_path server_pid tmux_pane client_name client_tty pane_tty]
  unexpected_keys = payload.keys - allowed_keys
  abort("unexpected explicit payload keys: #{unexpected_keys.join(",")}") unless unexpected_keys.empty?
  abort("explicit payload leaked session_id") if payload.key?("session_id")
  abort("explicit payload leaked window_id") if payload.key?("window_id")
  abort("expected explicit plugin payload") unless payload["socket_path"]&.start_with?("/")
  abort("expected server pid") unless payload["server_pid"].is_a?(Integer)
  abort("expected client tty proof") unless payload["client_tty"]&.start_with?("/dev/")
  abort("expected pane tty proof") unless payload["pane_tty"]&.start_with?("/dev/")
  abort("expected client proof name") unless payload["client_name"] && payload["client_name"].bytesize <= 256
' "$capture_path"

client_proof="$(smoke_tmux show-options -gqv @ibudo-tmux-clients | awk -F, '{print $1}')"

fake_tmux_dir="$tmp_dir/fake-tmux-bin"
mkdir -p "$fake_tmux_dir"
cat >"$fake_tmux_dir/tmux" <<'FAKE_TMUX'
#!/bin/sh

if [ "$1" = "display-message" ]; then
  exit 0
fi

if [ "$1" = "show-options" ]; then
  option="$3"
  prefix="@ibudo-tmux-client-$SMOKE_FAKE_TMUX_CLIENT_PROOF-"
  case "$option" in
    @ibudo-tmux-enabled) printf 'on\n' ;;
    @ibudo-tmux-helper) printf '%s\n' "$SMOKE_FAKE_TMUX_HELPER" ;;
    "$prefix"socket) printf '%s\n' "$SMOKE_FAKE_TMUX_IBUDO_SOCKET" ;;
    "$prefix"app-boot) printf 'boot-plugin\n' ;;
    "$prefix"workspace) printf 'workspace-plugin\n' ;;
    "$prefix"workspace-tab) printf 'tab-plugin\n' ;;
    "$prefix"pane) printf 'pane-plugin\n' ;;
    "$prefix"name) printf 'client-without-tty\n' ;;
    "$prefix"tty) exit 0 ;;
    "$prefix"tmux-socket) printf '/private/tmp/fake-tmux/default\n' ;;
    "$prefix"tmux-pid) printf '12345\n' ;;
    "$prefix"session) printf '$1\n' ;;
    "$prefix"window) printf '@1\n' ;;
    "$prefix"tmux-pane) printf '%%1\n' ;;
    "$prefix"pane-tty) printf '/dev/ttys999\n' ;;
    "$prefix"primary) printf '%s\n' "$SMOKE_FAKE_TMUX_CLIENT_PROOF" ;;
  esac
  exit 0
fi

if [ "$1" = "set-option" ]; then
  exit 0
fi

exit 0
FAKE_TMUX
chmod +x "$fake_tmux_dir/tmux"

for action in register update; do
  missing_client_tty_kind="tool_context.tmux.$action"
  missing_client_tty_count="$(lifecycle_count "$missing_client_tty_kind")"
  PATH="$fake_tmux_dir:$PATH" \
  SMOKE_FAKE_TMUX_CLIENT_PROOF="$client_proof" \
  SMOKE_FAKE_TMUX_HELPER="$helper" \
  SMOKE_FAKE_TMUX_IBUDO_SOCKET="$socket_path" \
  IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
  "$sync_script" "$action"
  [ "$(lifecycle_count "$missing_client_tty_kind")" = "$missing_client_tty_count" ] || {
    printf 'sync %s sent lifecycle without client_tty\n' "$action" >&2
    exit 1
  }
done

smoke_tmux new-session -d -s smoke_two '/bin/sh'
(
  ruby -rpty -e '
    env = {
      "TERM" => "xterm-256color",
      "IBUDO_SOCKET_PATH" => ARGV.fetch(1),
      "IBUDO_APP_BOOT_ID" => "boot-plugin",
      "IBUDO_WORKSPACE_ID" => "workspace-plugin",
      "IBUDO_WORKSPACE_TAB_ID" => "tab-process",
      "IBUDO_PANE_ID" => "pane-process"
    }
    PTY.spawn(env, "tmux", "-f", "/dev/null", "-L", ARGV.fetch(0), "attach-session", "-t", "smoke_two") do |reader, _writer, pid|
      Thread.new do
        begin
          reader.read
        rescue Errno::EIO
        end
      end
      sleep 300
      Process.kill("TERM", pid) rescue nil
    end
  ' "$tmux_socket" "$socket_path"
) >/dev/null 2>&1 &
tmux_client_pid_two=$!
deadline=$((SECONDS + 5))
second_client_name=""
while [ "$SECONDS" -le "$deadline" ]; do
  second_client_name="$(smoke_tmux list-clients -F '#{client_name} #{session_name}' 2>/dev/null | awk '$2 == "smoke_two" { print $1; exit }')"
  [ -n "$second_client_name" ] && break
  sleep 0.1
done
[ -n "$second_client_name" ] || {
  printf 'expected second attached tmux client\n' >&2
  exit 1
}

smoke_tmux switch-client -c "$second_client_name" -t smoke_two 2>/dev/null || true
second_pane_facts="$(smoke_tmux list-panes -t smoke_two -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' | sed -n '1p')"
second_session="$(printf '%s\n' "$second_pane_facts" | awk -F'|' '{print $1}')"
second_window="$(printf '%s\n' "$second_pane_facts" | awk -F'|' '{print $2}')"
second_pane="$(printf '%s\n' "$second_pane_facts" | awk -F'|' '{print $3}')"
second_pane_tty="$(printf '%s\n' "$second_pane_facts" | awk -F'|' '{print $4}')"
second_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$second_client_name" '$1 == client { print $2; exit }')"
second_client_pid="$(smoke_tmux list-clients -F '#{client_name} #{client_pid}' | awk -v client="$second_client_name" '$1 == client { print $2; exit }')"
second_client_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$second_client_name" | shasum -a 256 | awk '{print $1}')"
second_client_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$second_client_tty" | shasum -a 256 | awk '{print $1}')"
second_client_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$second_pane" | shasum -a 256 | awk '{print $1}')"
smoke_tmux new-session -d -s smoke_auto_pair '/bin/sh'
(
  ruby -rpty -e '
    env = {
      "TERM" => "xterm-256color",
      "IBUDO_SOCKET_PATH" => ARGV.fetch(1),
      "IBUDO_APP_BOOT_ID" => "boot-plugin",
      "IBUDO_WORKSPACE_ID" => "workspace-plugin",
      "IBUDO_WORKSPACE_TAB_ID" => "tab-auto-pair",
      "IBUDO_PANE_ID" => "pane-auto-pair"
    }
    PTY.spawn(env, "tmux", "-f", "/dev/null", "-L", ARGV.fetch(0), "attach-session", "-t", "smoke_auto_pair") do |reader, _writer, pid|
      Thread.new do
        begin
          reader.read
        rescue Errno::EIO
        end
      end
      sleep 300
      Process.kill("TERM", pid) rescue nil
    end
  ' "$tmux_socket" "$socket_path"
) >/dev/null 2>&1 &
tmux_client_pid_auto_pair=$!
deadline=$((SECONDS + 5))
auto_pair_client_name=""
while [ "$SECONDS" -le "$deadline" ]; do
  auto_pair_client_name="$(smoke_tmux list-clients -F '#{client_name} #{session_name}' 2>/dev/null | awk '$2 == "smoke_auto_pair" { print $1; exit }')"
  [ -n "$auto_pair_client_name" ] && break
  sleep 0.1
done
[ -n "$auto_pair_client_name" ] || {
  printf 'expected auto-pair attached tmux client\n' >&2
  exit 1
}
smoke_tmux switch-client -c "$auto_pair_client_name" -t smoke_auto_pair 2>/dev/null || true
auto_pair_pane_facts="$(smoke_tmux list-panes -t smoke_auto_pair -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' | sed -n '1p')"
auto_pair_session="$(printf '%s\n' "$auto_pair_pane_facts" | awk -F'|' '{print $1}')"
auto_pair_window="$(printf '%s\n' "$auto_pair_pane_facts" | awk -F'|' '{print $2}')"
auto_pair_pane="$(printf '%s\n' "$auto_pair_pane_facts" | awk -F'|' '{print $3}')"
auto_pair_pane_tty="$(printf '%s\n' "$auto_pair_pane_facts" | awk -F'|' '{print $4}')"
auto_pair_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$auto_pair_client_name" '$1 == client { print $2; exit }')"
auto_pair_client_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$auto_pair_client_name" | shasum -a 256 | awk '{print $1}')"
auto_pair_client_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$auto_pair_client_tty" | shasum -a 256 | awk '{print $1}')"
auto_pair_client_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$auto_pair_pane" | shasum -a 256 | awk '{print $1}')"
for proof in "$second_client_proof" "$second_client_tty_proof" "$second_client_pane_proof" "$auto_pair_client_proof" "$auto_pair_client_tty_proof" "$auto_pair_client_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$second_client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-pane-$auto_pair_client_pane_proof-client" 2>/dev/null || true
auto_pair_load_before="$(request_count)"
auto_pair_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 2 ))
run_plugin_load_with_ambient_client "$second_client_name" "$second_client_tty" "$second_session" "$second_window" "$second_pane" "$second_pane_tty"
wait_for_lifecycle_count tool_context.tmux.register "$auto_pair_expected_registers"
assert_client_mapping_facts "$second_client_proof" "pane-process" "$second_client_name" "$second_session" "$second_window" "$second_pane"
assert_client_mapping_facts "$auto_pair_client_proof" "pane-auto-pair" "$auto_pair_client_name" "$auto_pair_session" "$auto_pair_window" "$auto_pair_pane"
assert_lifecycle_payload_after "$auto_pair_load_before" tool_context.tmux.register pane-process "$second_pane"
assert_lifecycle_payload_after "$auto_pair_load_before" tool_context.tmux.register pane-auto-pair "$auto_pair_pane"
for proof in "$second_client_proof" "$second_client_tty_proof" "$second_client_pane_proof" "$auto_pair_client_proof" "$auto_pair_client_tty_proof" "$auto_pair_client_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$second_client_proof" "off"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$auto_pair_client_proof" "off"
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$second_client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$auto_pair_client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-pane-$second_client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-pane-$auto_pair_client_pane_proof-client" 2>/dev/null || true
smoke_tmux detach-client -t "$auto_pair_client_name" 2>/dev/null || true
kill "$tmux_client_pid_auto_pair" 2>/dev/null || true
wait "$tmux_client_pid_auto_pair" 2>/dev/null || true
tmux_client_pid_auto_pair=""
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$auto_pair_client_name" >/dev/null; do
  sleep 0.1
done
smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$auto_pair_client_name" >/dev/null && {
  printf 'auto-pair client stayed attached after regression smoke\n' >&2
  exit 1
}
smoke_tmux set-option -gq @ibudo-tmux-enabled off
run_disabled_plugin_reload
smoke_tmux set-option -gq @ibudo-tmux-enabled on
normal_update_environment="$(smoke_tmux show-options -gqv update-environment)"
smoke_tmux set-option -gq update-environment ""
previous_clients="$tmp_dir/previous-clients.txt"
smoke_tmux list-clients -F '#{client_name}' >"$previous_clients"
(
  ruby -rpty -e '
    PTY.spawn("env", "-i", "TERM=xterm-256color", "PATH=#{ENV.fetch("PATH")}", "tmux", "-f", "/dev/null", "-L", ARGV.fetch(0), "attach-session", "-t", "smoke") do |reader, _writer, pid|
      Thread.new do
        begin
          reader.read
        rescue Errno::EIO
        end
      end
      sleep 300
      Process.kill("TERM", pid) rescue nil
    end
  ' "$tmux_socket"
) >/dev/null 2>&1 &
tmux_client_pid_three=$!
deadline=$((SECONDS + 5))
normal_client_name=""
while [ "$SECONDS" -le "$deadline" ]; do
  normal_client_name="$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fxv -f "$previous_clients" | sed -n '1p' || true)"
  [ -n "$normal_client_name" ] && break
  sleep 0.1
done
[ -n "$normal_client_name" ] || {
  printf 'expected normal attached tmux client for multi-client smoke\n' >&2
  exit 1
}
smoke_tmux set-option -gq update-environment "$normal_update_environment"
normal_client_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$normal_client_name" | shasum -a 256 | awk '{print $1}')"

for proof in "$client_proof" "$client_name_proof" "$client_tty_proof" "$client_pane_proof" "$second_client_proof" "$second_client_tty_proof" "$second_client_pane_proof" "$normal_client_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-environment -g IBUDO_SOCKET_PATH "$socket_path"
smoke_tmux set-environment -g IBUDO_APP_BOOT_ID "boot-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_ID "workspace-plugin"
smoke_tmux set-environment -g IBUDO_WORKSPACE_TAB_ID "tab-global-leak"
smoke_tmux set-environment -g IBUDO_PANE_ID "pane-global-leak"
smoke_tmux switch-client -c "$second_client_name" -t smoke_two 2>/dev/null || true
multi_client_before="$(request_count)"
multi_client_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
run_plugin_load
wait_for_lifecycle_count tool_context.tmux.register "$multi_client_expected_registers"
assert_client_mapping_absent "$client_proof"
assert_client_mapping_absent "$client_name_proof"
assert_client_mapping_absent "$client_tty_proof"
assert_client_mapping_absent "$client_pane_proof"
assert_client_mapping_absent "$normal_client_proof"
assert_client_mapping "$second_client_proof" "pane-process" "$second_pane"
assert_client_list_count "$second_client_proof" 1
mapped_after_multi_client_load="$(smoke_tmux show-options -gqv @ibudo-tmux-clients)"
[ "$mapped_after_multi_client_load" = "$second_client_proof" ] || {
  printf 'multi-client plugin load registered unexpected clients: %s\n' "$mapped_after_multi_client_load" >&2
  exit 1
}
assert_lifecycle_after "$multi_client_before" tool_context.tmux.register pane-process "$second_pane"
clear_client_mapping "$second_client_proof"
clear_client_mapping "$second_client_tty_proof"
clear_client_mapping "$second_client_pane_proof"
smoke_tmux set-option -gq @ibudo-tmux-clients ""
hook_leak_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$normal_client_name" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$normal_client_name" \
IBUDO_TMUX_SESSION_ID="$tmux_session" \
IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$tmux_pane" \
IBUDO_TMUX_PANE_TTY="$tmux_pane_tty" \
env -u IBUDO_SOCKET_PATH -u IBUDO_APP_BOOT_ID -u IBUDO_WORKSPACE_ID -u IBUDO_WORKSPACE_TAB_ID -u IBUDO_PANE_ID -u IBUDO_TMUX_CLIENT_TTY -u IBUDO_TMUX_CLIENT_PID \
"$sync_script" update
assert_client_mapping_absent "$normal_client_proof"
[ "$(request_count)" = "$hook_leak_before" ] || {
  printf 'hook fallback leaked global identity for normal client\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$second_pane" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$second_client_name" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$second_client_name" \
IBUDO_TMUX_CLIENT_TTY="$second_client_tty" \
IBUDO_TMUX_CLIENT_PID="$second_client_pid" \
IBUDO_TMUX_SESSION_ID="$second_session" \
IBUDO_TMUX_WINDOW_ID="$second_window" \
IBUDO_TMUX_PANE_ID="$second_pane" \
IBUDO_TMUX_PANE_TTY="$second_pane_tty" \
"$plugin" __seed "" process
assert_client_mapping "$second_client_proof" "pane-process" "$second_pane"
clear_client_mapping "$second_client_proof"
clear_client_mapping "$second_client_tty_proof"
clear_client_mapping "$second_client_pane_proof"
hook_process_expected_updates=$(( $(lifecycle_count tool_context.tmux.update) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$second_pane" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$second_client_name" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$second_client_name" \
IBUDO_TMUX_CLIENT_TTY="$second_client_tty" \
IBUDO_TMUX_CLIENT_PID="$second_client_pid" \
IBUDO_TMUX_SESSION_ID="$second_session" \
IBUDO_TMUX_WINDOW_ID="$second_window" \
IBUDO_TMUX_PANE_ID="$second_pane" \
IBUDO_TMUX_PANE_TTY="$second_pane_tty" \
"$sync_script" update
actual_hook_process_pane="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-pane")"
[ "$actual_hook_process_pane" = "pane-process" ] || {
  printf 'hook process fallback stored pane %s for process client\n' "$actual_hook_process_pane" >&2
  exit 1
}
assert_client_mapping "$second_client_proof" "pane-process" "$second_pane"
wait_for_lifecycle_count tool_context.tmux.update "$hook_process_expected_updates"
assert_client_mapping "$second_client_proof" "pane-process" "$second_pane"
clear_client_mapping "$second_client_proof"
clear_client_mapping "$second_client_tty_proof"
clear_client_mapping "$second_client_pane_proof"
seed_client_mapping "$client_proof" "pane-stale-shared" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$second_pane" "$second_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof"
stale_pane_alias_before="$(request_count)"
stale_pane_alias_expected_updates=$(( $(lifecycle_count tool_context.tmux.update) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$second_pane" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$second_client_name" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$second_client_name" \
IBUDO_TMUX_CLIENT_TTY="$second_client_tty" \
IBUDO_TMUX_CLIENT_PID="$second_client_pid" \
IBUDO_TMUX_SESSION_ID="$second_session" \
IBUDO_TMUX_WINDOW_ID="$second_window" \
IBUDO_TMUX_PANE_ID="$second_pane" \
IBUDO_TMUX_PANE_TTY="$second_pane_tty" \
"$sync_script" update
wait_for_lifecycle_count tool_context.tmux.update "$stale_pane_alias_expected_updates"
assert_lifecycle_after "$stale_pane_alias_before" tool_context.tmux.update pane-process "$second_pane"
assert_client_mapping "$second_client_proof" "pane-process" "$second_pane"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-name")" = "$tmux_client_name" ] || {
  printf 'client hook reused stale pane alias for wrong client\n' >&2
  exit 1
}
clear_client_mapping "$second_client_proof"
clear_client_mapping "$second_client_tty_proof"
clear_client_mapping "$second_client_pane_proof"
smoke_tmux set-option -gu "@ibudo-tmux-pane-$second_client_pane_proof-client" 2>/dev/null || true
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof"

second_bootstrap_before="$(request_count)"
second_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
smoke_tmux send-keys -t "$second_pane" \
  "IBUDO_SOCKET_PATH=$socket_path IBUDO_APP_BOOT_ID=boot-plugin IBUDO_WORKSPACE_ID=workspace-plugin IBUDO_WORKSPACE_TAB_ID=tab-second IBUDO_PANE_ID=pane-second '$plugin' bootstrap" C-m
wait_for_lifecycle_count tool_context.tmux.register "$second_expected_registers"
assert_lifecycle_after "$second_bootstrap_before" tool_context.tmux.register pane-second "$second_pane"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-pane")" = "pane-plugin" ] || {
  printf 'first bootstrap mapping missing after second bootstrap\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-pane")" = "pane-second" ] || {
  printf 'second bootstrap did not store second Ibudo pane mapping\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-tmux-pane")" = "$second_pane" ] || {
  printf 'second bootstrap did not store second tmux pane mapping\n' >&2
  exit 1
}
[ "$client_proof" != "$second_client_proof" ] || {
  printf 'bootstrap reused first client proof for second client\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-primary")" = "$client_proof" ] || {
  printf 'first client proof is not primary\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-primary")" = "$second_client_proof" ] || {
  printf 'second client proof is not primary\n' >&2
  exit 1
}
mapped_clients=",$(smoke_tmux show-options -gqv @ibudo-tmux-clients),"
case "$mapped_clients" in
  *",$client_proof,"*) ;;
  *)
    printf 'bootstrap did not keep first client mapping\n' >&2
    exit 1
    ;;
esac
case "$mapped_clients" in
  *",$second_client_proof,"*) ;;
  *)
    printf 'bootstrap did not keep second client mapping\n' >&2
    exit 1
    ;;
esac

actual_detach_before="$(request_count)"
smoke_tmux detach-client -t "$tmux_client_name"
wait_for_lifecycle_pane_after "$actual_detach_before" tool_context.tmux.unregister pane-plugin
wait_for_option_absent "@ibudo-tmux-client-$client_proof-socket"
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-socket")" ] || {
  printf 'client-detached hook cleared second client mapping\n' >&2
  exit 1
}
kill "$tmux_client_pid" 2>/dev/null || true
wait "$tmux_client_pid" 2>/dev/null || true
tmux_client_pid=""
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof"

hook_window_facts="$(smoke_tmux new-window -d -P -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' -t smoke_two '/bin/sh')"
hook_window_session="$(printf '%s\n' "$hook_window_facts" | awk -F'|' '{print $1}')"
hook_window="$(printf '%s\n' "$hook_window_facts" | awk -F'|' '{print $2}')"
hook_window_pane="$(printf '%s\n' "$hook_window_facts" | awk -F'|' '{print $3}')"
hook_window_pane_tty="$(printf '%s\n' "$hook_window_facts" | awk -F'|' '{print $4}')"
hook_window_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:hook-window-client" | shasum -a 256 | awk '{print $1}')"
seed_client_mapping "$hook_window_proof" "pane-window-hook" "hook-window-client" "" "$hook_window_session" "$hook_window" "$hook_window_pane" "$hook_window_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof,$hook_window_proof"
actual_window_before="$(request_count)"
smoke_tmux kill-window -t "$hook_window"
wait_for_lifecycle_pane_after "$actual_window_before" tool_context.tmux.unregister pane-window-hook
wait_for_option_absent "@ibudo-tmux-client-$hook_window_proof-socket"
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-socket")" ] || {
  printf 'window-unlinked hook cleared second client mapping\n' >&2
  exit 1
}

hook_session_facts="$(smoke_tmux new-session -d -s hook_session -P -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' '/bin/sh')"
hook_session="$(printf '%s\n' "$hook_session_facts" | awk -F'|' '{print $1}')"
hook_session_window="$(printf '%s\n' "$hook_session_facts" | awk -F'|' '{print $2}')"
hook_session_pane="$(printf '%s\n' "$hook_session_facts" | awk -F'|' '{print $3}')"
hook_session_pane_tty="$(printf '%s\n' "$hook_session_facts" | awk -F'|' '{print $4}')"
hook_session_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:hook-session-client" | shasum -a 256 | awk '{print $1}')"
seed_client_mapping "$hook_session_proof" "pane-session-hook" "hook-session-client" "" "$hook_session" "$hook_session_window" "$hook_session_pane" "$hook_session_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof,$hook_session_proof"
actual_session_before="$(request_count)"
smoke_tmux kill-session -t "$hook_session"
wait_for_lifecycle_pane_after "$actual_session_before" tool_context.tmux.unregister pane-session-hook
wait_for_option_absent "@ibudo-tmux-client-$hook_session_proof-socket"
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-socket")" ] || {
  printf 'session-closed hook cleared second client mapping\n' >&2
  exit 1
}
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof"

run_installed_hook global client-attached "$client_proof" "$tmux_pane" tool_context.tmux.register pane-plugin "$tmux_pane"

for hook_family in client-active client-session-changed session-window-changed; do
  run_installed_hook global "$hook_family" "$second_client_proof" "$second_pane" tool_context.tmux.update pane-second "$second_pane"
done
run_installed_hook window window-pane-changed "$second_client_proof" "$second_pane" tool_context.tmux.update pane-second "$second_pane"

run_installed_hook global client-detached "$client_proof" "$tmux_pane" tool_context.tmux.unregister pane-plugin -
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-socket")" ] || {
  printf 'client-detached hook cleared second client mapping\n' >&2
  exit 1
}
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof"

for hook_family in pane-exited pane-died window-unlinked session-closed; do
  seed_client_mapping "$second_client_proof" "pane-second" "$second_client_name" "$second_client_tty" "$second_session" "$second_window" "$second_pane" "$second_pane_tty"
  smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof"
  case "$hook_family" in
    pane-exited|pane-died) run_installed_hook window "$hook_family" "$second_client_proof" "$second_pane" tool_context.tmux.unregister pane-second - ;;
    *) run_installed_hook global "$hook_family" "$second_client_proof" "$second_pane" tool_context.tmux.unregister pane-second - ;;
  esac
  [ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-socket")" ] || {
    printf '%s hook cleared first client mapping\n' "$hook_family" >&2
    exit 1
  }
done

seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
replacement_pane_facts="$(smoke_tmux split-window -d -P -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' -t "$tmux_pane" '/bin/sh')"
replacement_session="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $1}')"
replacement_window="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $2}')"
replacement_pane="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $3}')"
replacement_pane_tty="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $4}')"
smoke_tmux select-pane -t "$tmux_pane"
actual_pane_change_before="$(request_count)"
smoke_tmux select-pane -t "$replacement_pane"
wait_for_lifecycle_pane_after "$actual_pane_change_before" tool_context.tmux.update pane-plugin
assert_lifecycle_after "$actual_pane_change_before" tool_context.tmux.update pane-plugin "$replacement_pane"
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
empty_hook_pane_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$replacement_pane" \
IBUDO_TMUX_HOOK_SCOPE=pane \
IBUDO_TMUX_HOOK_PANE= \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_SESSION_ID="$replacement_session" \
IBUDO_TMUX_WINDOW_ID="$replacement_window" \
IBUDO_TMUX_PANE_ID="$replacement_pane" \
IBUDO_TMUX_PANE_TTY="$replacement_pane_tty" \
"$sync_script" update
assert_lifecycle_after "$empty_hook_pane_before" tool_context.tmux.update pane-plugin "$replacement_pane"
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
previous_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$tmux_pane" | shasum -a 256 | awk '{print $1}')"
replacement_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$replacement_pane" | shasum -a 256 | awk '{print $1}')"
replacement_update_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$replacement_pane" IBUDO_TMUX_CLIENT_PROOF="$client_proof" "$sync_script" update
assert_lifecycle_after "$replacement_update_before" tool_context.tmux.update pane-plugin "$replacement_pane"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-session")" = "$replacement_session" ] || {
  printf 'sync update did not persist replacement session\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-window")" = "$replacement_window" ] || {
  printf 'sync update did not persist replacement window\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-tmux-pane")" = "$replacement_pane" ] || {
  printf 'sync update did not persist replacement pane\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-pane-tty")" = "$replacement_pane_tty" ] || {
  printf 'sync update did not persist replacement pane tty\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-pane-$replacement_pane_proof-client")" = "$client_proof" ] || {
  printf 'sync update did not store replacement pane proof\n' >&2
  exit 1
}
[ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-pane-$previous_pane_proof-client")" ] || {
  printf 'sync update kept stale pane proof\n' >&2
  exit 1
}
[ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$previous_pane_proof-socket")" ] || {
  printf 'sync update kept stale pane alias mapping\n' >&2
  exit 1
}
replacement_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")"
[ -n "$replacement_lease" ] || {
  printf 'sync update did not schedule replacement heartbeat\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$replacement_pane" "$heartbeat_script" tick "$client_proof" "$replacement_lease"
assert_lifecycle_after "$replacement_update_before" tool_context.tmux.heartbeat pane-plugin -
assert_lifecycle_instances_match_after "$replacement_update_before" tool_context.tmux.update tool_context.tmux.heartbeat pane-plugin
smoke_tmux select-pane -t "$tmux_pane"
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"

seed_client_mapping "$second_client_proof" "pane-second" "$second_client_name" "$second_client_tty" "$second_session" "$second_window" "$second_pane" "$second_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof"
for proof_and_pane in "$client_proof pane-plugin $tmux_pane" "$second_client_proof pane-second $second_pane"; do
  proof="$(printf '%s\n' "$proof_and_pane" | awk '{print $1}')"
  ibudo_pane="$(printf '%s\n' "$proof_and_pane" | awk '{print $2}')"
  tmux_pane_for_proof="$(printf '%s\n' "$proof_and_pane" | awk '{print $3}')"
  lease="lease-$proof"
  smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$proof" on
  smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$proof" "$lease"
  before_hook_count="$(request_count)"
  TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane_for_proof" IBUDO_TMUX_CLIENT_PROOF="$proof" "$sync_script" update
  assert_lifecycle_after "$before_hook_count" tool_context.tmux.update "$ibudo_pane" "$tmux_pane_for_proof"
  lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$proof")"
  [ -n "$lease" ] || {
    printf 'sync update did not schedule heartbeat for %s\n' "$proof" >&2
    exit 1
  }
  TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane_for_proof" "$heartbeat_script" tick "$proof" "$lease"
  assert_lifecycle_after "$before_hook_count" tool_context.tmux.heartbeat "$ibudo_pane" -
  assert_lifecycle_instances_match_after "$before_hook_count" tool_context.tmux.update tool_context.tmux.heartbeat "$ibudo_pane"
done

wrong_window_proof="000-window-fallback"
hook_window_client="hook-window-sync-client"
hook_window_client_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$hook_window_client" | shasum -a 256 | awk '{print $1}')"
seed_client_mapping "$wrong_window_proof" "pane-window-wrong" "wrong-window-client" "" "$replacement_session" "$replacement_window" "$tmux_pane" "$tmux_pane_tty"
seed_client_mapping "$hook_window_client_proof" "pane-window-client" "$hook_window_client" "" "$replacement_session" "$replacement_window" "$replacement_pane" "$replacement_pane_tty"
window_hook_client_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$replacement_pane" \
IBUDO_TMUX_HOOK_SCOPE=window \
IBUDO_TMUX_HOOK_CLIENT="$hook_window_client" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_SESSION_ID="$replacement_session" \
IBUDO_TMUX_HOOK_WINDOW="$replacement_window" \
IBUDO_TMUX_WINDOW_ID="$replacement_window" \
IBUDO_TMUX_PANE_ID="$replacement_pane" \
IBUDO_TMUX_PANE_TTY="$replacement_pane_tty" \
"$sync_script" update
assert_lifecycle_after "$window_hook_client_before" tool_context.tmux.update pane-window-client "$replacement_pane"

wrong_session_proof="000-session-fallback"
hook_session_client="hook-session-sync-client"
hook_session_client_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$hook_session_client" | shasum -a 256 | awk '{print $1}')"
seed_client_mapping "$wrong_session_proof" "pane-session-wrong" "wrong-session-client" "" "$replacement_session" "$replacement_window" "$tmux_pane" "$tmux_pane_tty"
seed_client_mapping "$hook_session_client_proof" "pane-session-client" "$hook_session_client" "" "$replacement_session" "$replacement_window" "$replacement_pane" "$replacement_pane_tty"
session_hook_client_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$replacement_pane" \
IBUDO_TMUX_HOOK_SCOPE=session \
IBUDO_TMUX_HOOK_CLIENT="$hook_session_client" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_HOOK_SESSION="$replacement_session" \
IBUDO_TMUX_SESSION_ID="$replacement_session" \
IBUDO_TMUX_WINDOW_ID="$replacement_window" \
IBUDO_TMUX_PANE_ID="$replacement_pane" \
IBUDO_TMUX_PANE_TTY="$replacement_pane_tty" \
"$sync_script" update
assert_lifecycle_after "$session_hook_client_before" tool_context.tmux.update pane-session-client "$replacement_pane"

smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof"
for proof in "$client_proof" "$second_client_proof"; do
  smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$proof" off
  smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$proof" 2>/dev/null || true
done
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof"

run_plugin_load
run_plugin_load
before_heartbeat_count="$(lifecycle_count tool_context.tmux.heartbeat)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" schedule "$client_proof"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" schedule "$client_proof"
wait_for_heartbeat_delta "$before_heartbeat_count" 1 2
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" "current-lease-smoke"
before_stale_tick_count="$(lifecycle_count tool_context.tmux.heartbeat)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "stale-lease-smoke"
[ "$(lifecycle_count tool_context.tmux.heartbeat)" = "$before_stale_tick_count" ] || {
  printf 'stale heartbeat lease sent request\n' >&2
  exit 1
}

smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 99
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof"
unregister_identity_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_SESSION_ID="$tmux_session" \
IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$tmux_pane" \
IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" \
IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
IBUDO_TMUX_PANE_TTY="$tmux_pane_tty" \
IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
"$sync_script" update
assert_lifecycle_after "$unregister_identity_before" tool_context.tmux.update pane-plugin "$tmux_pane"
expected_unregisters=$(( $(lifecycle_count tool_context.tmux.unregister) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$replacement_pane" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_SESSION_ID="$replacement_session" \
IBUDO_TMUX_WINDOW_ID="$replacement_window" \
IBUDO_TMUX_PANE_ID="$replacement_pane" \
IBUDO_TMUX_CLIENT_NAME="$second_client_name" \
IBUDO_TMUX_CLIENT_TTY="$second_client_tty" \
IBUDO_TMUX_PANE_TTY="$replacement_pane_tty" \
IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
"$unregister_script"
deadline=$((SECONDS + 8))
while [ "$SECONDS" -le "$deadline" ] && [ "$(lifecycle_count tool_context.tmux.unregister)" -lt "$expected_unregisters" ]; do
  sleep 0.1
done
if [ "$(lifecycle_count tool_context.tmux.unregister)" -lt "$expected_unregisters" ]; then
  printf 'expected at least %s requests for tool_context.tmux.unregister\n' "$expected_unregisters" >&2
  smoke_tmux show-options -g | grep -F "$client_proof" >&2 || true
  exit 1
fi
assert_lifecycle_instances_match_after "$unregister_identity_before" tool_context.tmux.update tool_context.tmux.unregister pane-plugin
[ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-socket")" ] || {
  printf 'unregister did not clear client socket mapping\n' >&2
  exit 1
}
case ",$(smoke_tmux show-options -gqv @ibudo-tmux-clients)," in
  *",$client_proof,"*)
    printf 'unregister did not remove client from list\n' >&2
    exit 1
    ;;
esac

smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-socket" "$socket_path"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-app-boot" "boot-plugin"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-workspace" "workspace-plugin"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-workspace-tab" "tab-plugin"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-pane" "pane-plugin"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-name" "$tmux_client_name"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-tty" "$tmux_client_tty"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-pane-tty" "$tmux_pane_tty"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-tmux-socket" "$tmux_socket_path"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-tmux-pid" "$tmux_pid"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-session" "$tmux_session"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-window" "$tmux_window"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-tmux-pane" "$tmux_pane"

kill "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
server_pid=""
rm -f "$socket_path"
smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 99
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-failures-$client_proof" 0
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" "current-lease-smoke"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "current-lease-smoke"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" "current-lease-smoke"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "current-lease-smoke"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" "current-lease-smoke"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "current-lease-smoke"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = "off" ] || {
  printf 'heartbeat stayed active after repeated endpoint-unavailable results\n' >&2
  exit 1
}

ruby -rsocket -rjson -rtimeout -e '
  socket_path = ARGV.fetch(0)
  capture_path = ARGV.fetch(1)
  File.unlink(socket_path) if File.exist?(socket_path)
  server = UNIXServer.new(socket_path)
  begin
    loop do
      client = Timeout.timeout(30) { server.accept }
      body = client.read
      request = JSON.parse(body)
      File.open(capture_path, "a") { |file| file.puts(JSON.generate(request)) }
      response = if request.dig("intent", "kind") == "context.current"
        { "ok" => true, "schema_version" => 1, "request_id" => request["request_id"], "data" => { "context_generation" => 8 } }
      else
        { "ok" => true, "schema_version" => 1, "request_id" => request["request_id"], "data" => {} }
      end
      client.write(JSON.generate(response))
      client.close
    end
  rescue Timeout::Error
  end
  server.close
' "$socket_path" "$capture_path" &
server_pid=$!
wait_for_socket

before_resume_count="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" IBUDO_TMUX_CLIENT_PROOF="$client_proof" "$sync_script" update
assert_lifecycle_after "$before_resume_count" tool_context.tmux.update pane-plugin "$tmux_pane"
resume_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")"
[ -n "$resume_lease" ] || {
  printf 'hook/reload did not resume heartbeat lease after endpoint recovery\n' >&2
  exit 1
}
before_resume_count="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "$resume_lease"
assert_lifecycle_after "$before_resume_count" tool_context.tmux.heartbeat pane-plugin -

smoke_tmux kill-server

smoke_tmux new-session -d -s disabled 'sleep 300'
smoke_tmux set-option -gq @ibudo-tmux-enabled off
smoke_tmux run-shell "$plugin"
[ -z "$(smoke_tmux show-hooks -g client-attached | grep -F "$plugin_root/scripts/" || true)" ] || {
  printf 'disabled plugin installed hooks\n' >&2
  exit 1
}
smoke_tmux kill-server

run_unsupported_format_case() {
  missing_format="$1"
  fake_bin="$tmp_dir/fake-bin-$missing_format"
  fake_log="$tmp_dir/fake-tmux-$missing_format.log"
  fake_store="$tmp_dir/fake-tmux-$missing_format.options"
  mkdir -p "$fake_bin"
  : >"$fake_store"
  cat >"$fake_bin/tmux" <<'FAKE_TMUX'
#!/bin/sh
printf '%s\n' "$*" >> "$IBUDO_FAKE_TMUX_LOG"

stored_option() {
  [ -n "${IBUDO_FAKE_TMUX_STORE:-}" ] || return 1
  [ -f "$IBUDO_FAKE_TMUX_STORE" ] || return 1
  awk -F '	' -v option="$1" '
    $1 == option {
      value = substr($0, length($1) + 2)
      found = 1
    }
    END {
      if (found) {
        print value
      } else {
        exit 1
      }
    }
  ' "$IBUDO_FAKE_TMUX_STORE"
}

store_option() {
  [ -n "${IBUDO_FAKE_TMUX_STORE:-}" ] || return 0
  option="$1"
  value="$2"
  tmp_store="$IBUDO_FAKE_TMUX_STORE.$$"
  [ -f "$IBUDO_FAKE_TMUX_STORE" ] || : >"$IBUDO_FAKE_TMUX_STORE"
  awk -F '	' -v option="$option" '$1 != option' "$IBUDO_FAKE_TMUX_STORE" >"$tmp_store"
  printf '%s\t%s\n' "$option" "$value" >>"$tmp_store"
  mv "$tmp_store" "$IBUDO_FAKE_TMUX_STORE"
}

unset_option() {
  [ -n "${IBUDO_FAKE_TMUX_STORE:-}" ] || return 0
  [ -f "$IBUDO_FAKE_TMUX_STORE" ] || return 0
  tmp_store="$IBUDO_FAKE_TMUX_STORE.$$"
  awk -F '	' -v option="$1" '$1 != option' "$IBUDO_FAKE_TMUX_STORE" >"$tmp_store"
  mv "$tmp_store" "$IBUDO_FAKE_TMUX_STORE"
}

case "$1" in
  show-options)
    if [ "${2:-}" = "-gqv" ]; then
      stored_option "$3"
      exit $?
    fi
    if [ "${2:-}" = "-g" ] && [ "$#" -eq 2 ]; then
      [ -f "${IBUDO_FAKE_TMUX_STORE:-}" ] || exit 0
      awk -F '	' '{ print $1 " " substr($0, length($1) + 2) }' "$IBUDO_FAKE_TMUX_STORE"
      exit 0
    fi
    exit 1
    ;;
  list-clients)
    printf '%s\n' "fake-client"
    exit 0
    ;;
  set-option)
    if [ "${2:-}" = "-gq" ]; then
      store_option "$3" "${4:-}"
    elif [ "${2:-}" = "-gu" ]; then
      unset_option "$3"
    fi
    if [ "${3:-}" = "@ibudo-tmux-diagnostic" ] && [ "${4:-}" = "unsupported-tmux-surface" ]; then
      printf '%s\n' "diagnostic=unsupported-tmux-surface" >> "$IBUDO_FAKE_TMUX_LOG"
    elif [ "${2:-}" = "-gq" ] && [ "${3:-}" = "@ibudo-tmux-diagnostic" ] && [ "${4:-}" = "unsupported-tmux-surface" ]; then
      printf '%s\n' "diagnostic=unsupported-tmux-surface" >> "$IBUDO_FAKE_TMUX_LOG"
    fi
    exit 0
    ;;
  display-message)
    if [ "$2" = "-p" ]; then
      case "$3" in
        '#{socket_path}') printf '%s\n' "/private/tmp/fake-tmux/default" ;;
        '#{pid}') printf '%s\n' "4242" ;;
        '#{client_name}') printf '%s\n' "fake-client" ;;
        '#{hook_client}') printf '%s\n' "fake-client" ;;
        '#{client_tty}') printf '%s\n' "/dev/ttys777" ;;
        '#{session_id}') printf '%s\n' '$1' ;;
        '#{window_id}') printf '%s\n' '@1' ;;
        '#{pane_id}') printf '%s\n' '%1' ;;
        '#{pane_tty}') printf '%s\n' "/dev/ttys888" ;;
      esac
      exit 0
    fi
    if [ "$2" = "-vp" ]; then
      if [ "$3" = "-c" ]; then
        format="$5"
      else
        format="$3"
      fi
      format="${format#'#{'}"
      format="${format%'}'}"
      if [ "$format" = "$IBUDO_FAKE_TMUX_MISSING_FORMAT" ]; then
        printf "format '%s' not found\n" "$format"
        exit 0
      fi
      if [ "$format" = "hook_client" ]; then
        printf "found #{}: hook_client\n"
      else
        printf "format '%s' found: fake\n" "$format"
      fi
      exit 0
    fi
    exit 0
    ;;
  show-hooks) exit 0 ;;
  *) exit 0 ;;
esac
FAKE_TMUX
  chmod +x "$fake_bin/tmux"
  IBUDO_FAKE_TMUX_LOG="$fake_log" \
  IBUDO_FAKE_TMUX_STORE="$fake_store" \
  IBUDO_FAKE_TMUX_MISSING_FORMAT="$missing_format" \
  PATH="$fake_bin:$PATH" \
  "$plugin"
  grep -F "diagnostic=unsupported-tmux-surface" "$fake_log" >/dev/null || {
    printf 'unsupported tmux surface missing %s did not record diagnostic\n' "$missing_format" >&2
    exit 1
  }
  if grep -F "set-hook" "$fake_log" >/dev/null; then
    printf 'unsupported tmux surface missing %s attempted hook installation\n' "$missing_format" >&2
    exit 1
  fi
  : >"$fake_log"
  : >"$fake_store"
  before_unsupported_bootstrap_count="$(request_count)"
  IBUDO_FAKE_TMUX_LOG="$fake_log" \
  IBUDO_FAKE_TMUX_STORE="$fake_store" \
  IBUDO_FAKE_TMUX_MISSING_FORMAT="$missing_format" \
  PATH="$fake_bin:$PATH" \
  IBUDO_SOCKET_PATH="$socket_path" \
  IBUDO_APP_BOOT_ID="boot-plugin" \
  IBUDO_WORKSPACE_ID="workspace-plugin" \
  IBUDO_WORKSPACE_TAB_ID="tab-plugin" \
  IBUDO_PANE_ID="pane-plugin" \
  "$plugin" bootstrap
  grep -F "diagnostic=unsupported-tmux-surface" "$fake_log" >/dev/null || {
    printf 'unsupported bootstrap missing %s did not record diagnostic\n' "$missing_format" >&2
    exit 1
  }
  [ "$(request_count)" = "$before_unsupported_bootstrap_count" ] || {
    printf 'unsupported bootstrap missing %s sent lifecycle request\n' "$missing_format" >&2
    exit 1
  }
  if grep -F "set-option -gq @ibudo-tmux-client-" "$fake_log" >/dev/null; then
    printf 'unsupported bootstrap missing %s seeded client mapping\n' "$missing_format" >&2
    exit 1
  fi
}

run_unsupported_format_case client_tty
run_unsupported_format_case hook_client

if smoke_tmux info >/dev/null 2>&1; then
  printf 'disposable tmux server remained after smoke cleanup point\n' >&2
  exit 1
fi

printf '%s\n' "ibudo-tmux smoke passed"
