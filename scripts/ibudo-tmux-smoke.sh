#!/bin/sh

set -eu

repo_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
plugin_root="$repo_root/Ibudo/tool-integrations/ibudo-tmux"
compat_helper="$plugin_root/ibudo-tmux"
helper="$plugin_root/bin/ibudo-tmux"
plugin="$plugin_root/ibudo.tmux"
sync_script="$plugin_root/scripts/sync.sh"
heartbeat_script="$plugin_root/scripts/heartbeat.sh"
recovery_script="$plugin_root/scripts/recovery.sh"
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

start_control_server() {
  ruby -rsocket -rjson -rtimeout -e '
    socket_path = ARGV.fetch(0)
    capture_path = ARGV.fetch(1)
    File.unlink(socket_path) if File.exist?(socket_path)
    server = UNIXServer.new(socket_path)
    File.write(capture_path, "") unless File.exist?(capture_path)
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
}

cleanup() {
  if [ "${tmux_observer_pid:-}" ]; then
    kill "$tmux_observer_pid" 2>/dev/null || true
    wait "$tmux_observer_pid" 2>/dev/null || true
  fi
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
  if [ "${tmux_client_pid_recovery:-}" ]; then
    kill "$tmux_client_pid_recovery" 2>/dev/null || true
    wait "$tmux_client_pid_recovery" 2>/dev/null || true
  fi
  if [ "${tmux_client_pid_disabled_detach:-}" ]; then
    kill "$tmux_client_pid_disabled_detach" 2>/dev/null || true
    wait "$tmux_client_pid_disabled_detach" 2>/dev/null || true
  fi
  if [ "${rebound_server_pid:-}" ]; then
    kill "$rebound_server_pid" 2>/dev/null || true
    wait "$rebound_server_pid" 2>/dev/null || true
  fi
  smoke_tmux kill-server 2>/dev/null || true
  [ -z "${tmux_socket_path:-}" ] || rm -f "$tmux_socket_path"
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

# A stale recovery route should try the namespace's replacement socket once.
ruby -rjson -rsocket -e '
  status, helper = ARGV
  ENV.update(
    "IBUDO_NAMESPACE" => "IbudoDebug", "IBUDO_SOCKET_PATH" => "/fixture/stale.sock",
    "IBUDO_TMUX_RECOVERY" => "1", "IBUDO_APP_BOOT_ID" => "boot",
    "IBUDO_WORKSPACE_ID" => "workspace", "IBUDO_WORKSPACE_TAB_ID" => "tab",
    "IBUDO_PANE_ID" => "pane", "IBUDO_TMUX_STATUS_FILE" => status
  )
  File.open(status, File::WRONLY | File::CREAT | File::EXCL, 0o600).close
  class << File
    def read(path)
      abort("wrong namespace: #{path}") unless path == "/tmp/ibudo-#{Process.uid}/IbudoDebug/endpoint.json"
      JSON.generate("socket_path" => "/fixture/replacement.sock")
    end
  end
  attempts = []
  UNIXSocket.define_singleton_method(:new) do |path|
    attempts << path
    raise Errno::ENOENT if path == "/fixture/stale.sock"
    Struct.new(:reply) do
      def write(_); end
      def close_write; end
      def read; reply; end
      def close; end
    end.new(JSON.generate("ok" => true))
  end
  ARGV.replace(["heartbeat"])
  begin
    load helper
  rescue SystemExit
    abort("wrong socket attempts: #{attempts}") unless attempts == ["/fixture/stale.sock", "/fixture/replacement.sock"]
    abort("recovery retry failed") unless File.open(status, &:read) == "ok:/fixture/replacement.sock"
  end
' "$tmp_dir/namespace-retry" "$helper"

assert_executable "$plugin"
assert_executable "$helper"
assert_executable "$compat_helper"
assert_executable "$sync_script"
assert_executable "$heartbeat_script"
assert_executable "$recovery_script"
assert_executable "$unregister_script"
ruby -c "$helper" >/dev/null
sh -n "$sync_script"
sh -n "$heartbeat_script"
sh -n "$recovery_script"
sh -n "$unregister_script"
ruby -e '
  checks = [
    [ARGV.fetch(0), "seed_client_mapping()", "register_seeded_client()"]
  ]
  checks.each do |path, start_marker, end_marker|
    source = File.read(path)
    body = source.split(start_marker, 2).fetch(1).split(end_marker, 2).fetch(0)
    primary = body.rindex(%q[set-option -gq "$prefix-epoch"])
    primary ||= body.rindex(%q[option_set "@ibudo-tmux-client-$client_proof-epoch"])
    alias_epoch = body.rindex(%q[option_set "@ibudo-tmux-client-$current_pane_proof-epoch"]) ||
      body.rindex(%q[option_set "@ibudo-tmux-client-$pane_proof-epoch"])
    clients = body.rindex(%q[append_client "$client_proof"])
    abort("primary epoch was not the final mapping publication in #{path}") unless primary && alias_epoch && clients && primary > alias_epoch && primary > clients
  end
  sync_source = File.read(ARGV.fetch(1))
  commit_body = sync_source.split("commit_client_mapping()", 2).fetch(1).split("refresh_client_mapping()", 2).fetch(0)
  slots = commit_body[/for mapping_slot in ([a-z ]+); do/, 1].to_s.split
  alias_commit = slots.index("pane")
  primary_commit = slots.index("primary")
  refresh_body = sync_source.split("refresh_client_mapping()", 2).fetch(1).split(%q[enabled="$(option_get], 2).fetch(0)
  clients = refresh_body.index(%q[append_client "$client_proof"])
  commit = refresh_body.index(%q[commit_client_mapping "$current_tty_proof" "$current_pane_proof"])
  abort("primary epoch was not the final mapping publication in #{ARGV.fetch(1)}") unless
    alias_commit && primary_commit && clients && commit && primary_commit > alias_commit && commit > clients
  ownership_checks = [
    [ARGV.fetch(1), "acquire_mapping_lock()", "record_result()", "tmux wait-for -L", "mapping_lock=\"$lock_name\""],
    [ARGV.fetch(2), "lock_recovery()", "unlock_recovery()", "tmux wait-for -L", "recovery_lock=\"$lock_name\""],
    [ARGV.fetch(3), "acquire_mapping_lock()", "handle_signal()", "tmux wait-for -L", "mapping_lock=\"$lock_name\""],
    [ARGV.fetch(0), "seed_client_mapping()", "register_seeded_client()", "acquire_mapping_lock \"$client_proof\"", "seed_mapping_lock=\"$client_proof\""]
  ]
  ownership_checks.each do |path, start_marker, end_marker, acquire_marker, ownership_marker|
    source = File.read(path)
    body = source.split(start_marker, 2).fetch(1).split(end_marker, 2).fetch(0)
    acquire = body.index(acquire_marker)
    ownership = body.index(ownership_marker)
    abort("lock ownership preceded successful acquisition in #{path}") unless acquire && ownership && ownership > acquire
  end
  runtime_acquire = sync_source.index(%q[acquire_runtime_lock || exit 0])
  runtime_gate = sync_source.index(%q[[ "$(option_get "@ibudo-tmux-runtime-state")" != inactive ] || exit 0])
  mapping_publish = sync_source.index(%q[refresh_client_mapping "$published_epoch"])
  helper_start = sync_source.index(%q["$(option_get "@ibudo-tmux-helper")" "$action"])
  abort("sync publication was not runtime-gated") unless runtime_acquire && runtime_gate && mapping_publish &&
    runtime_acquire < runtime_gate && runtime_gate < mapping_publish
  abort("sync registration started before successor publication") unless helper_start && mapping_publish < helper_start
  plugin_source = File.read(ARGV.fetch(0))
  cleanup_body = plugin_source.split("cleanup_runtime()", 2).fetch(1).split("install_hooks()", 2).fetch(0)
  cleanup_lock = cleanup_body.index(%q[acquire_runtime_lock])
  cleanup_gate = cleanup_body.index(%q[option_set "@ibudo-tmux-runtime-state" inactive])
  cleanup_unset = cleanup_body.index(%q[option_unset "@ibudo-tmux-clients"])
  abort("runtime cleanup was not serialized before mapping removal") unless cleanup_lock && cleanup_gate && cleanup_unset &&
    cleanup_lock < cleanup_gate && cleanup_gate < cleanup_unset
  seed_body = plugin_source.split("seed_client_mapping()", 2).fetch(1).split("register_seeded_client()", 2).fetch(0)
  seed_runtime_lock = seed_body.index(%q[acquire_runtime_lock])
  seed_runtime_gate = seed_body.index(%q{[ "$(option_get "@ibudo-tmux-runtime-state")" = inactive })
  seed_publish = seed_body.index(%q[store_client_mapping "$client_proof" "$client_proof"])
  abort("seed publication was not runtime-gated") unless seed_runtime_lock && seed_runtime_gate && seed_publish &&
    seed_runtime_lock < seed_runtime_gate && seed_runtime_gate < seed_publish
' "$plugin" "$sync_script" "$recovery_script" "$unregister_script"

sh "$repo_root/scripts/ibudo-tmux-startup-smoke.sh"
start_control_server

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

unsafe_recovery_before="$(wc -l < "$capture_path" | tr -d ' ')"
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-smoke" \
IBUDO_WORKSPACE_ID="workspace-smoke" \
IBUDO_WORKSPACE_TAB_ID="tab-smoke" \
IBUDO_PANE_ID="pane-smoke" \
IBUDO_TMUX_RECOVERY=1 \
IBUDO_TMUX_RECOVERY_REASON="/tmp/socket" \
IBUDO_TMUX_RECOVERY_ATTEMPT=1 \
IBUDO_TMUX_RECOVERY_BINDING_EPOCH="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" \
TMUX="/private/tmp/tmux-501/default,12345,0" \
TMUX_PANE="%3" \
TTY="/dev/ttys001" \
"$helper" register
unsafe_recovery_after="$(wc -l < "$capture_path" | tr -d ' ')"
[ "$unsafe_recovery_after" = "$unsafe_recovery_before" ] || {
  printf 'untrusted recovery reason reached local control\n' >&2
  exit 1
}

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

identity_fake_dir="$tmp_dir/identity-fake-bin"
mkdir -p "$identity_fake_dir"
cat >"$identity_fake_dir/tmux" <<'IDENTITY_TMUX'
#!/bin/sh
printf '%s\n' "$$" >"$SMOKE_IDENTITY_PID_FILE"
trap 'exit 143' TERM
case "$SMOKE_IDENTITY_MODE" in
  hang)
    while :; do sleep 0.01; done
    ;;
  overflow)
    awk 'BEGIN { for (i = 0; i < 70000; i++) printf "x" }'
    while :; do sleep 0.01; done
    ;;
esac
IDENTITY_TMUX
chmod +x "$identity_fake_dir/tmux"
for identity_mode in hang overflow; do
  identity_pid_file="$tmp_dir/identity-$identity_mode.pid"
  identity_started="$(date +%s)"
  identity_output="$(PATH="$identity_fake_dir:$PATH" \
    SMOKE_IDENTITY_MODE="$identity_mode" SMOKE_IDENTITY_PID_FILE="$identity_pid_file" \
    TMUX_PANE=%1 \
    "$helper" identity --pane %1)"
  identity_elapsed=$(( $(date +%s) - identity_started ))
  [ -z "$identity_output" ] || {
    printf 'bounded identity query emitted output for %s tmux\n' "$identity_mode" >&2
    exit 1
  }
  [ "$identity_elapsed" -le 2 ] || {
    printf 'bounded identity query exceeded deadline for %s tmux\n' "$identity_mode" >&2
    exit 1
  }
  identity_child_pid="$(cat "$identity_pid_file" 2>/dev/null || true)"
  [ -z "$identity_child_pid" ] || ! kill -0 "$identity_child_pid" 2>/dev/null || {
    printf 'bounded identity query retained %s tmux process\n' "$identity_mode" >&2
    exit 1
  }
done

many_identity_fake_dir="$tmp_dir/many-identity-fake-bin"
mkdir -p "$many_identity_fake_dir"
many_identity_socket="/private/tmp/many-identity/default"
many_identity_pid=4242
many_identity_pane=%1
many_identity_pane_proof="$(printf '%s' "$many_identity_socket|$many_identity_pid|pane:$many_identity_pane" | shasum -a 256 | awk '{ print $1 }')"
many_identity_client_proof=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
many_identity_epoch=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
cat >"$many_identity_fake_dir/tmux" <<'MANY_IDENTITY_TMUX'
#!/bin/sh
case "$1" in
  display-message)
    printf '%s|%s\n' "$SMOKE_MANY_SOCKET" "$SMOKE_MANY_PID"
    ;;
  list-panes)
    printf '%s\n' "$SMOKE_MANY_PANE"
    ;;
  list-clients)
    printf '%s\n' 'many-client|/dev/ttys901'
    ;;
  show-options)
    if [ "${2:-}" = -g ]; then
      index=1
      while [ "$index" -le 50 ]; do
        proof="$(printf '%064d' "$index")"
        printf '@ibudo-tmux-client-%s-tmux-pane %s\n' "$proof" "$SMOKE_MANY_PANE"
        index=$((index + 1))
      done
      exit 0
    fi
    [ "${2:-}" = -gqv ] || exit 1
    sleep 0.03
    option="${3:-}"
    [ "$option" = @ibudo-tmux-enabled ] && { printf '%s\n' on; exit 0; }
    [ "$option" = @ibudo-tmux-runtime-state ] && { printf '%s\n' active; exit 0; }
    if [ "$option" = "@ibudo-tmux-pane-$SMOKE_MANY_PANE_PROOF-client" ]; then
      printf '%s\n' "$SMOKE_MANY_CLIENT_PROOF"
      exit 0
    fi
    suffix="${option#@ibudo-tmux-client-}"
    suffix="${suffix#*-}"
    case "$suffix" in
      registered-epoch|epoch) printf '%s\n' "$SMOKE_MANY_EPOCH" ;;
      socket) printf '%s\n' /private/tmp/ibudo.sock ;;
      app-boot) printf '%s\n' boot-many ;;
      workspace) printf '%s\n' workspace-many ;;
      workspace-tab) printf '%s\n' tab-many ;;
      pane) printf '%s\n' pane-many ;;
      name) printf '%s\n' many-client ;;
      tty) printf '%s\n' /dev/ttys901 ;;
      pane-tty) printf '%s\n' /dev/ttys902 ;;
      tmux-socket) printf '%s\n' "$SMOKE_MANY_SOCKET" ;;
      tmux-pid) printf '%s\n' "$SMOKE_MANY_PID" ;;
      tmux-pane) printf '%s\n' "$SMOKE_MANY_PANE" ;;
      session) printf '%s\n' '$1' ;;
      window) printf '%s\n' '@1' ;;
      primary) printf '%s\n' "$SMOKE_MANY_CLIENT_PROOF" ;;
      *) exit 1 ;;
    esac
    ;;
esac
MANY_IDENTITY_TMUX
chmod +x "$many_identity_fake_dir/tmux"
many_identity_started="$(date +%s)"
many_identity_output="$(PATH="$many_identity_fake_dir:$PATH" \
  SMOKE_MANY_SOCKET="$many_identity_socket" \
  SMOKE_MANY_PID="$many_identity_pid" \
  SMOKE_MANY_PANE="$many_identity_pane" \
  SMOKE_MANY_PANE_PROOF="$many_identity_pane_proof" \
  SMOKE_MANY_CLIENT_PROOF="$many_identity_client_proof" \
  SMOKE_MANY_EPOCH="$many_identity_epoch" \
  TMUX_PANE="$many_identity_pane" \
  "$helper" identity --pane "$many_identity_pane")"
many_identity_elapsed=$(( $(date +%s) - many_identity_started ))
[ -z "$many_identity_output" ] || {
  printf 'aggregate-bounded many-record identity query emitted output\n' >&2
  exit 1
}
[ "$many_identity_elapsed" -le 2 ] || {
  printf 'aggregate-bounded many-record identity query exceeded deadline\n' >&2
  exit 1
}

request_count() {
  ruby -e 'puts File.readlines(ARGV.fetch(0), chomp: true).length' "$capture_path"
}

wait_for_request_quiescence() {
  deadline=$((SECONDS + 2))
  previous="$(request_count)"
  while [ "$SECONDS" -le "$deadline" ]; do
    sleep 0.05
    current="$(request_count)"
    [ "$current" = "$previous" ] && return 0
    previous="$current"
  done
  printf 'lifecycle requests did not quiesce\n' >&2
  exit 1
}

lifecycle_count() {
  ruby -rjson -e '
    kind = ARGV.fetch(1)
    requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
    puts requests.count { |request| request.dig("intent", "kind") == kind }
  ' "$capture_path" "$1"
}

lifecycle_pane_count() {
  ruby -rjson -e '
    kind = ARGV.fetch(1)
    pane = "pane:#{ARGV.fetch(2)}"
    requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
    puts requests.count { |request| request.dig("intent", "kind") == kind && request.dig("address", "pane") == pane }
  ' "$capture_path" "$1" "$2"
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
  deadline=$((SECONDS + 15))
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
    request = requests.drop(before).find do |candidate|
      candidate.dig("intent", "kind") == kind && candidate.dig("address", "pane") == pane
    end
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

assert_binding_identity() {
  proof="$1"
  tmux_pane_id="$2"
  ibudo_pane_id="${3:-pane-auto-load}"
  expected_epoch="${4:-}"
  output="$(TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane_id" "$helper" identity --pane "$tmux_pane_id")"
  [ -n "$output" ] || {
    smoke_tmux show-options -g | grep -E '@ibudo-tmux-(client|pane)-' >&2 || true
    smoke_tmux list-clients -F '#{client_name}|#{client_tty}|#{session_id}|#{window_id}|#{pane_id}' >&2 || true
    printf 'identity query returned no output for %s\n' "$tmux_pane_id" >&2
    exit 1
  }
  expected_client_name="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-name")"
  expected_client_tty="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-tty")"
  expected_pane_tty="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-pane-tty")"
  ruby -rjson -e '
    identity = JSON.parse(ARGV.fetch(0))
    abort("expected identity schema version") unless identity["schema_version"] == 1
    abort("expected binding epoch") unless identity["binding_epoch"].is_a?(String) && !identity["binding_epoch"].empty?
    abort("expected current client proof") unless identity["client_proof"] == ARGV.fetch(1)
    abort("expected requested pane") unless identity["requested_pane"] == ARGV.fetch(2)
    abort("expected matching tmux pane") unless identity.dig("tmux", "pane") == ARGV.fetch(2)
    abort("expected matching tmux server") unless identity.dig("tmux", "socket_path") == ARGV.fetch(3)
    abort("expected current route") unless identity.dig("ibudo", "pane_id") == ARGV.fetch(4)
    abort("expected binding epoch #{ARGV.fetch(5)}") unless ARGV.fetch(5).empty? || identity["binding_epoch"] == ARGV.fetch(5)
    abort("expected current client name") unless identity.dig("tmux", "client_name") == ARGV.fetch(6)
    abort("expected current client tty") unless identity.dig("tmux", "client_tty") == ARGV.fetch(7)
    abort("expected current pane tty") unless identity.dig("tmux", "pane_tty") == ARGV.fetch(8)
  ' "$output" "$proof" "$tmux_pane_id" "$tmux_socket_path" "$ibudo_pane_id" "$expected_epoch" \
    "$expected_client_name" "$expected_client_tty" "$expected_pane_tty"
}

assert_no_binding_identity() {
  tmux_pane_id="$1"
  caller_pane_id="${2:-$tmux_pane_id}"
  output="$(TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$caller_pane_id" "$helper" identity --pane "$tmux_pane_id")"
  [ -z "$output" ] || {
    printf 'identity query returned adoptable output for invalid mapping: %s\n' "$output" >&2
    exit 1
  }
}

sync_exact_client_placement() {
  TMUX="$tmux_socket_path,$tmux_pid,0" \
  TMUX_PANE="$3" \
  IBUDO_SOCKET_PATH="$socket_path" \
  IBUDO_APP_BOOT_ID="boot-plugin" \
  IBUDO_WORKSPACE_ID="workspace-plugin" \
  IBUDO_WORKSPACE_TAB_ID="tab-plugin" \
  IBUDO_PANE_ID="pane-auto-load" \
  IBUDO_TMUX_CURRENT_IDENTITY=1 \
  IBUDO_TMUX_HOOK_SCOPE=client \
  IBUDO_TMUX_HOOK_CLIENT="$tmux_client_name" \
  IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
  IBUDO_TMUX_SERVER_PID="$tmux_pid" \
  IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" \
  IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
  IBUDO_TMUX_SESSION_ID="$1" \
  IBUDO_TMUX_WINDOW_ID="$2" \
  IBUDO_TMUX_PANE_ID="$3" \
  IBUDO_TMUX_PANE_TTY="$4" \
  "$sync_script" update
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
  for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch registered-epoch; do
    smoke_tmux set-option -gu "@ibudo-tmux-client-$proof-$suffix" 2>/dev/null || true
  done
  for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch; do
    smoke_tmux set-option -gu "@ibudo-tmux-commit-backup-$proof-$suffix" 2>/dev/null || true
  done
  smoke_tmux set-option -gu "@ibudo-tmux-client-$proof-commit-pending" 2>/dev/null || true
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
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-epoch" "$(printf '%s' "$proof|$ibudo_pane|$tmux_pane_id" | shasum -a 256 | awk '{print $1}')"
  smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-registered-epoch" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-epoch")"
  pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$tmux_pane_id" | shasum -a 256 | awk '{print $1}')"
  smoke_tmux set-option -gq "@ibudo-tmux-pane-$pane_proof-client" "$proof"
}

set_owned_mapping_field() {
  primary="$1"
  suffix="$2"
  value="$3"
  owned_proofs="$(smoke_tmux show-options -g |
    awk -v primary="$primary" '
      $1 ~ /^@ibudo-tmux-client-/ && $1 ~ /-primary$/ && $2 == primary {
        proof = $1
        sub(/^@ibudo-tmux-client-/, "", proof)
        sub(/-primary$/, "", proof)
        print proof
      }
    ')"
  for proof in $owned_proofs; do
    smoke_tmux set-option -gq "@ibudo-tmux-client-$proof-$suffix" "$value"
  done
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

invoke_installed_hook() {
  scope="$1"
  hook="$2"
  proof="$3"
  command="$(installed_hook_command "$scope" "$hook")"
  hook_client_name="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-name")"
  [ -n "$hook_client_name" ] || {
    printf 'installed hook test has no attached client target for %s\n' "$hook" >&2
    exit 1
  }
  resolvable_command="$(printf '%s\n' "$command" | sed \
    -e 's/#{q:hook_client}/#{q:client_name}/g' \
    -e 's/#{q:hook_session}/#{q:session_id}/g' \
    -e 's/#{q:hook_window}/#{q:window_id}/g' \
    -e 's/#{q:hook_pane}/#{q:pane_id}/g')"
  expanded_command="$(smoke_tmux display-message -p -c "$hook_client_name" "$resolvable_command")"
  [ -n "$expanded_command" ] || {
    printf 'tmux did not expand installed hook command for %s\n' "$hook" >&2
    exit 1
  }
  smoke_tmux if-shell true "$expanded_command"
}

run_installed_hook() {
  scope="$1"
  hook="$2"
  proof="$3"
  pane="$4"
  expected_kind="$5"
  expected_ibudo_pane="$6"
  expected_tmux_pane="${7:--}"
  before_hook_count="$(request_count)"
  invoke_installed_hook "$scope" "$hook" "$proof"
  wait_for_lifecycle_pane_after "$before_hook_count" "$expected_kind" "$expected_ibudo_pane"
  assert_lifecycle_after "$before_hook_count" "$expected_kind" "$expected_ibudo_pane" "$expected_tmux_pane"
  sleep 3
}

run_plugin_load() {
  marker="loading-$$-$SECONDS"
  smoke_tmux set-option -gq @ibudo-tmux-diagnostic "$marker"
  smoke_tmux set-option -gq @ibudo-tmux-load-complete "pending-$marker"
  smoke_tmux run-shell -b "IBUDO_TMUX_LOAD_MARKER='$marker' '$plugin'"
  deadline=$((SECONDS + 15))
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
  deadline=$((SECONDS + 15))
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
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  headless_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-epoch")"
  [ -n "$headless_epoch" ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-registered-epoch")" = "$headless_epoch" ] && break
  sleep 0.05
done
[ -n "$headless_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-registered-epoch")" = "$headless_epoch" ] || {
  printf 'headless registration did not commit before detach\n' >&2
  exit 1
}
smoke_tmux set-option -gq @ibudo-tmux-clients "$headless_ibudo_client_proof"
assert_client_mapping_absent "$client_name_proof"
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
headless_detach_unregisters=$(( $(lifecycle_count tool_context.tmux.unregister) + 1 ))
headless_mapping_lock="ibudo-tmux-mapping-$headless_ibudo_client_proof"
headless_stable_epoch=""
headless_stable_observations=0
deadline=$((SECONDS + 8))
while [ "$SECONDS" -le "$deadline" ] && [ "$headless_stable_observations" -lt 3 ]; do
  smoke_tmux wait-for -L "$headless_mapping_lock"
  headless_drained_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-epoch")"
  headless_drained_registered="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-registered-epoch")"
  headless_drained_pending="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-commit-pending")"
  smoke_tmux wait-for -U "$headless_mapping_lock"
  if [ -n "$headless_drained_epoch" ] &&
    [ "$headless_drained_epoch" = "$headless_drained_registered" ] &&
    [ -z "$headless_drained_pending" ] &&
    [ "$headless_drained_epoch" = "$headless_stable_epoch" ]; then
    headless_stable_observations=$((headless_stable_observations + 1))
  else
    headless_stable_epoch="$headless_drained_epoch"
    headless_stable_observations=1
  fi
  sleep 0.5
done
[ "$headless_stable_observations" -ge 3 ] || {
  printf 'headless attach updates did not quiesce before detach\n' >&2
  exit 1
}
headless_epoch="$headless_stable_epoch"
observer_registers="$(lifecycle_count tool_context.tmux.register)"
observer_updates="$(lifecycle_count tool_context.tmux.update)"
ruby -ropen3 -e '
  Open3.popen2("tmux", "-L", ARGV.fetch(0), "-C", "attach-session", "-E", "-f", "ignore-size", "-t", "smoke") do |input, output, child|
    Thread.new { output.read }
    sleep 300
  end
' "$tmux_socket" >"$tmp_dir/control-observer.log" 2>&1 &
tmux_observer_pid=$!
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  observer_name="$(smoke_tmux list-clients -f '#{client_control_mode}' -F '#{client_name}' | sed -n '1p')"
  [ -z "$observer_name" ] || break
  sleep 0.1
done
[ -n "$observer_name" ] || { printf 'control observer failed to attach\n' >&2; exit 1; }
smoke_tmux list-clients -f '#{==:#{client_control_mode},0}' -F '#{client_name}' |
  grep -Fx "$observer_name" >/dev/null && { printf 'control observer remained discoverable\n' >&2; exit 1; }
wait_for_request_quiescence
[ "$(lifecycle_count tool_context.tmux.register)" = "$observer_registers" ] &&
  [ "$(lifecycle_count tool_context.tmux.update)" = "$observer_updates" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-epoch")" = "$headless_epoch" ] || {
  printf 'control observer attachment changed the real client route: registers=%s/%s updates=%s/%s epoch=%s/%s\n' \
    "$(lifecycle_count tool_context.tmux.register)" "$observer_registers" \
    "$(lifecycle_count tool_context.tmux.update)" "$observer_updates" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-epoch")" "$headless_epoch" >&2
  smoke_tmux show-options -g | grep '^@ibudo-tmux-client-' >&2
  tail -8 "$capture_path" >&2
  exit 1
}
observer_switch_before="$(request_count)"
observer_window="$(smoke_tmux new-window -d -P -F '#{window_id}' -t smoke -n observer-switch 'sleep 300')"
observer_pane="$(smoke_tmux list-panes -t "$observer_window" -F '#{pane_id}' | sed -n '1p')"
smoke_tmux select-window -t "$observer_window"
wait_for_lifecycle_pane_after "$observer_switch_before" tool_context.tmux.update pane-headless-process "$observer_pane"
assert_lifecycle_after "$observer_switch_before" tool_context.tmux.update pane-headless-process "$observer_pane"
observer_return_before="$(request_count)"
smoke_tmux select-window -t "$tmux_window"
wait_for_lifecycle_pane_after "$observer_return_before" tool_context.tmux.update pane-headless-process "$tmux_pane"
smoke_tmux kill-window -t "$observer_window"
run_plugin_load
wait_for_request_quiescence
observer_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$observer_name" | shasum -a 256 | awk '{print $1}')"
assert_client_mapping_absent "$observer_proof"
headless_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-epoch")"
[ -n "$headless_epoch" ] || { printf 'observer reload removed the real client route\n' >&2; exit 1; }
smoke_tmux detach-client -t "$observer_name"
kill "$tmux_observer_pid" 2>/dev/null || true
wait "$tmux_observer_pid" 2>/dev/null || true
tmux_observer_pid=""
wait_for_request_quiescence
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-epoch")" = "$headless_epoch" ] || {
  printf 'control observer detachment removed the real client route\n' >&2
  exit 1
}
smoke_tmux detach-client -t "$headless_ibudo_client_name" 2>/dev/null || true
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$headless_ibudo_client_name" >/dev/null; do
  sleep 0.1
done
smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$headless_ibudo_client_name" >/dev/null && {
  printf 'headless Ibudo client stayed attached after regression smoke\n' >&2
  exit 1
}
deadline=$((SECONDS + 8))
while [ "$SECONDS" -le "$deadline" ] &&
  [ "$(lifecycle_count tool_context.tmux.unregister)" -lt "$headless_detach_unregisters" ]; do
  sleep 0.1
done
[ "$(lifecycle_count tool_context.tmux.unregister)" -ge "$headless_detach_unregisters" ] || {
  printf 'headless detach did not unregister: hook=%s observed=%s epoch=%s registered=%s pending=%s mapping=%s\n' \
    "$(installed_hook_command global client-detached)" \
    "$headless_epoch" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-commit-pending")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$headless_ibudo_client_proof-socket")" >&2
  exit 1
}
kill "$tmux_client_pid_headless_ibudo" 2>/dev/null || true
wait "$tmux_client_pid_headless_ibudo" 2>/dev/null || true
tmux_client_pid_headless_ibudo=""
wait_for_option_absent "@ibudo-tmux-client-$headless_ibudo_client_proof-socket"
wait_for_request_quiescence

before_load_count="$(request_count)"
before_load_registers="$(lifecycle_count tool_context.tmux.register)"
before_load_updates="$(lifecycle_count tool_context.tmux.update)"
run_plugin_load
assert_overlong_load_marker_bounded
[ "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" = "supported" ] || {
  printf 'expected supported diagnostic\n' >&2
  exit 1
}
[ "$(lifecycle_count tool_context.tmux.register)" = "$before_load_registers" ] &&
  [ "$(lifecycle_count tool_context.tmux.update)" = "$before_load_updates" ] || {
  ruby -rjson -e '
    before = ARGV.fetch(1).to_i
    File.readlines(ARGV.fetch(0), chomp: true).drop(before).each do |line|
      request = JSON.parse(line)
      warn([request.dig("intent", "kind"), request.dig("address", "pane")].join(" "))
    end
  ' "$capture_path" "$before_load_count"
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

TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$plugin" unload
smoke_tmux detach-client -t "$tmux_client_name" 2>/dev/null || true
kill "$tmux_client_pid" 2>/dev/null || true
wait "$tmux_client_pid" 2>/dev/null || true
tmux_client_pid=""
kill "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
server_pid=""
rm -f "$socket_path"
previous_clients="$tmp_dir/route-client-previous.txt"
smoke_tmux list-clients -F '#{client_name}' >"$previous_clients"
(
  ruby -rpty -e '
    env = {
      "TERM" => "xterm-256color",
      "IBUDO_SOCKET_PATH" => ARGV.fetch(1),
      "IBUDO_APP_BOOT_ID" => "boot-plugin",
      "IBUDO_WORKSPACE_ID" => "workspace-plugin",
      "IBUDO_WORKSPACE_TAB_ID" => "tab-plugin",
      "IBUDO_PANE_ID" => "pane-auto-load"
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
tmux_client_pid=$!
deadline=$((SECONDS + 5))
tmux_client_name=""
while [ "$SECONDS" -le "$deadline" ]; do
  tmux_client_name="$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fxv -f "$previous_clients" | sed -n '1p' || true)"
  [ -n "$tmux_client_name" ] && break
  sleep 0.05
done
[ -n "$tmux_client_name" ] || {
  printf 'expected route-bearing attached tmux client\n' >&2
  exit 1
}
tmux_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$tmux_client_name" '$1 == client { print $2; exit }')"
client_name_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$tmux_client_name" | shasum -a 256 | awk '{print $1}')"
client_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$tmux_client_tty" | shasum -a 256 | awk '{print $1}')"
client_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$tmux_pane" | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq @ibudo-tmux-recovery-seconds 1
offline_load_before="$(request_count)"
offline_load_registers="$(lifecycle_count tool_context.tmux.register)"
run_plugin_load
assert_client_mapping "$client_name_proof" "pane-auto-load" "$tmux_pane"
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  offline_load_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_name_proof")"
  [ -n "$offline_load_lease" ] && break
  sleep 0.05
done
[ -n "$offline_load_lease" ] || {
  printf 'endpoint-unavailable plugin load did not enter recovery\n' >&2
  exit 1
}
[ "$(request_count)" = "$offline_load_before" ] &&
  [ "$(lifecycle_count tool_context.tmux.register)" = "$offline_load_registers" ] || {
    printf 'endpoint-unavailable plugin load unexpectedly reached local control\n' >&2
    exit 1
  }
offline_load_expected_registers=$((offline_load_registers + 1))
start_control_server
wait_for_lifecycle_count tool_context.tmux.register "$offline_load_expected_registers"
assert_lifecycle_after "$offline_load_before" tool_context.tmux.register pane-auto-load "$tmux_pane"
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_name_proof")" = registered ] && break
  sleep 0.05
done
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_name_proof")" = registered ] || {
  printf 'endpoint-ready recovery did not register without plugin reload\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_name_proof"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_name_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_name_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_name_proof" 2>/dev/null || true
for proof in "$client_name_proof" "$client_tty_proof" "$client_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gq @ibudo-tmux-clients ""
smoke_tmux set-option -gu "@ibudo-tmux-pane-$client_pane_proof-client" 2>/dev/null || true
smoke_tmux set-option -gq @ibudo-tmux-recovery-seconds 5

smoke_tmux detach-client -t "$tmux_client_name" 2>/dev/null || true
kill "$tmux_client_pid" 2>/dev/null || true
wait "$tmux_client_pid" 2>/dev/null || true
tmux_client_pid=""
previous_clients="$tmp_dir/legacy-client-previous.txt"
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
tmux_client_pid=$!
deadline=$((SECONDS + 5))
tmux_client_name=""
while [ "$SECONDS" -le "$deadline" ]; do
  tmux_client_name="$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fxv -f "$previous_clients" | sed -n '1p' || true)"
  [ -n "$tmux_client_name" ] && break
  sleep 0.05
done
[ -n "$tmux_client_name" ] || {
  printf 'expected legacy attached tmux client\n' >&2
  exit 1
}
tmux_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$tmux_client_name" '$1 == client { print $2; exit }')"
client_name_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$tmux_client_name" | shasum -a 256 | awk '{print $1}')"
client_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$tmux_client_tty" | shasum -a 256 | awk '{print $1}')"
client_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$tmux_pane" | shasum -a 256 | awk '{print $1}')"
auto_load_before="$(request_count)"
auto_load_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
run_plugin_load
case "$(installed_hook_command global client-active)" in
  *"$sync_script"*" queue-update"*) ;;
  *) printf 'installed active hook did not queue an epoch-captured update\n' >&2; exit 1 ;;
esac
case "$(installed_hook_command global client-detached)" in
  *"$unregister_script"*" queue"*) ;;
  *) printf 'installed detach hook did not queue an epoch-captured unregister\n' >&2; exit 1 ;;
esac
assert_client_mapping "$client_name_proof" "pane-auto-load" "$tmux_pane"
assert_client_mapping "$client_tty_proof" "pane-auto-load" "$tmux_pane"
assert_client_mapping "$client_pane_proof" "pane-auto-load" "$tmux_pane"
assert_client_list_count "$client_name_proof" 1
assert_binding_identity "$client_name_proof" "$tmux_pane"
smoke_tmux set-hook -gu client-active
placement_window="$(smoke_tmux new-window -d -P -F '#{window_id}' -t smoke: -n placement-rebind 'sleep 300')"
placement_pane_facts="$(smoke_tmux list-panes -t "$placement_window" -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' | sed -n '1p')"
placement_session="$(printf '%s\n' "$placement_pane_facts" | awk -F'|' '{ print $1 }')"
placement_window="$(printf '%s\n' "$placement_pane_facts" | awk -F'|' '{ print $2 }')"
placement_pane="$(printf '%s\n' "$placement_pane_facts" | awk -F'|' '{ print $3 }')"
placement_pane_tty="$(printf '%s\n' "$placement_pane_facts" | awk -F'|' '{ print $4 }')"
smoke_tmux switch-client -c "$tmux_client_name" -t "$placement_window"
assert_no_binding_identity "$tmux_pane"
sync_exact_client_placement "$placement_session" "$placement_window" "$placement_pane" "$placement_pane_tty"
assert_client_mapping "$client_name_proof" "pane-auto-load" "$placement_pane"
assert_binding_identity "$client_name_proof" "$placement_pane"
smoke_tmux switch-client -c "$tmux_client_name" -t "$tmux_window"
assert_no_binding_identity "$placement_pane"
sync_exact_client_placement "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
assert_client_mapping "$client_name_proof" "pane-auto-load" "$tmux_pane"
assert_binding_identity "$client_name_proof" "$tmux_pane"
smoke_tmux kill-window -t "$placement_window"
run_plugin_load
binding_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-epoch")"
assert_no_binding_identity "$tmux_pane" %999998
smoke_tmux set-option -gq @ibudo-tmux-enabled off
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gq @ibudo-tmux-enabled on
smoke_tmux set-option -gq @ibudo-tmux-runtime-state inactive
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gq @ibudo-tmux-runtime-state active
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-epoch" malformed
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-epoch" "$binding_epoch"
assert_no_binding_identity %999999
ambiguous_proof="$(printf '%s' ambiguous | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq "@ibudo-tmux-client-$ambiguous_proof-tmux-pane" "$tmux_pane"
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gu "@ibudo-tmux-client-$ambiguous_proof-tmux-pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-malformed-tmux-pane" "$tmux_pane"
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gu "@ibudo-tmux-client-malformed-tmux-pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-$ambiguous_proof-tmux-pane" "$tmux_pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-$ambiguous_proof-primary" "$ambiguous_proof"
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gu "@ibudo-tmux-client-$ambiguous_proof-tmux-pane"
smoke_tmux set-option -gu "@ibudo-tmux-client-$ambiguous_proof-primary"
for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch; do
  smoke_tmux set-option -gq "@ibudo-tmux-client-$ambiguous_proof-$suffix" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-$suffix")"
done
smoke_tmux set-option -gq "@ibudo-tmux-client-$ambiguous_proof-window" @999999
assert_no_binding_identity "$tmux_pane"
clear_client_mapping "$ambiguous_proof"
wait_for_lifecycle_count tool_context.tmux.register "$auto_load_expected_registers"
assert_lifecycle_after "$auto_load_before" tool_context.tmux.register pane-auto-load "$tmux_pane"
heartbeat_active_before_reload="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_name_proof")"
heartbeat_lease_before_reload="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_name_proof")"
[ "$heartbeat_active_before_reload" = "on" ] || {
  printf 'auto-bootstrap did not leave one heartbeat schedule active: lease=%s heartbeat_epoch=%s mapping_epoch=%s registered_epoch=%s recovery_active=%s\n' \
    "$heartbeat_lease_before_reload" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_name_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_name_proof")" >&2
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
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_name_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_name_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_name_proof" 2>/dev/null || true
binding_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-epoch")"
pending_epoch="$(printf '%s' "$client_name_proof|pending" | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-commit-pending" malformed
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gu "@ibudo-tmux-client-$client_name_proof-commit-pending"
for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch; do
  smoke_tmux set-option -gu "@ibudo-tmux-commit-backup-$client_name_proof-$suffix" 2>/dev/null || true
done
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-commit-pending" "$pending_epoch"
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gq "@ibudo-tmux-commit-backup-$client_name_proof-epoch" malformed
assert_no_binding_identity "$tmux_pane"
for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary; do
  smoke_tmux set-option -gq "@ibudo-tmux-commit-backup-$client_name_proof-$suffix" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-$suffix")"
done
smoke_tmux set-option -gq "@ibudo-tmux-commit-backup-$client_name_proof-epoch" "$binding_epoch"
assert_binding_identity "$client_name_proof" "$tmux_pane" pane-auto-load "$binding_epoch"
smoke_tmux set-option -gu "@ibudo-tmux-client-$client_name_proof-registered-epoch"
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-registered-epoch" malformed
assert_no_binding_identity "$tmux_pane"
third_epoch="$(printf '%s' "$client_name_proof|third" | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-registered-epoch" "$third_epoch"
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-registered-epoch" "$binding_epoch"
assert_binding_identity "$client_name_proof" "$tmux_pane" pane-auto-load "$binding_epoch"
third_complete_proof="$(printf '%s' "$client_name_proof|third-complete" | shasum -a 256 | awk '{print $1}')"
for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch; do
  smoke_tmux set-option -gq "@ibudo-tmux-client-$third_complete_proof-$suffix" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-$suffix")"
done
smoke_tmux set-option -gq "@ibudo-tmux-client-$third_complete_proof-primary" "$client_name_proof"
smoke_tmux set-option -gq "@ibudo-tmux-client-$third_complete_proof-epoch" "$third_epoch"
assert_no_binding_identity "$tmux_pane"
clear_client_mapping "$third_complete_proof"
third_partial_proof="$(printf '%s' "$client_name_proof|third-partial" | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq "@ibudo-tmux-client-$third_partial_proof-primary" "$client_name_proof"
smoke_tmux set-option -gq "@ibudo-tmux-client-$third_partial_proof-tmux-pane" "$tmux_pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-$third_partial_proof-epoch" "$third_epoch"
assert_no_binding_identity "$tmux_pane"
clear_client_mapping "$third_partial_proof"
pending_workspace="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-workspace")"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-epoch" "$pending_epoch"
smoke_tmux set-option -gu "@ibudo-tmux-client-$client_name_proof-workspace"
assert_no_binding_identity "$tmux_pane"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-workspace" "$pending_workspace"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-registered-epoch" "$pending_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_tty_proof-epoch")" = "$binding_epoch" ] || exit 1
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_pane_proof-epoch")" = "$binding_epoch" ] || exit 1
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-epoch")" = "$pending_epoch" ] || exit 1
assert_binding_identity "$client_name_proof" "$tmux_pane" pane-auto-load "$binding_epoch"
pending_conflict_proof="$(printf '%s' "$client_name_proof|pending-conflict" | shasum -a 256 | awk '{print $1}')"
for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch; do
  smoke_tmux set-option -gq "@ibudo-tmux-client-$pending_conflict_proof-$suffix" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-$suffix")"
done
smoke_tmux set-option -gq "@ibudo-tmux-client-$pending_conflict_proof-window" @999999
assert_no_binding_identity "$tmux_pane"
clear_client_mapping "$pending_conflict_proof"
assert_binding_identity "$client_name_proof" "$tmux_pane" pane-auto-load "$binding_epoch"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-epoch" "$binding_epoch"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_name_proof-registered-epoch" "$binding_epoch"
smoke_tmux set-option -gu "@ibudo-tmux-client-$client_name_proof-commit-pending"
for suffix in socket app-boot workspace workspace-tab pane name tty pane-tty tmux-socket tmux-pid session window tmux-pane primary epoch; do
  smoke_tmux set-option -gu "@ibudo-tmux-commit-backup-$client_name_proof-$suffix" 2>/dev/null || true
done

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
IBUDO_TMUX_CURRENT_IDENTITY=1 \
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
"$heartbeat_script" tick "missing-client-proof" "missing-lease" "missing-epoch"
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
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_name_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_name_proof" 2>/dev/null || true

mapping_lock_name="ibudo-tmux-mapping-$client_name_proof"
mapping_lock_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_name_proof-epoch")"
mapping_lock_contender_ready="$tmp_dir/mapping-lock-contender.ready"
smoke_tmux wait-for -L "$mapping_lock_name"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_TMUX_CLIENT_PROOF="$client_name_proof" \
  "$sync_script" update "$client_name_proof" "$mapping_lock_epoch" >/dev/null 2>&1 &
mapping_lock_waiter=$!
mapping_lock_waiter_child=""
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ -z "$mapping_lock_waiter_child" ]; do
  for child_pid in $(pgrep -P "$mapping_lock_waiter" 2>/dev/null || true); do
    case "$(ps -p "$child_pid" -o command= 2>/dev/null || true)" in
      *"tmux wait-for -L $mapping_lock_name"*) mapping_lock_waiter_child="$child_pid" ;;
    esac
  done
  [ -n "$mapping_lock_waiter_child" ] || sleep 0.01
done
[ -n "$mapping_lock_waiter_child" ] || {
  smoke_tmux wait-for -U "$mapping_lock_name"
  kill -KILL "$mapping_lock_waiter" 2>/dev/null || true
  wait "$mapping_lock_waiter" 2>/dev/null || true
  printf 'sync waiter did not block on the real mapping lock\n' >&2
  exit 1
}
kill -TERM "$mapping_lock_waiter"
sleep 0.2
kill -0 "$mapping_lock_waiter" 2>/dev/null || {
  smoke_tmux wait-for -U "$mapping_lock_name"
  wait "$mapping_lock_waiter" 2>/dev/null || true
  printf 'signaled sync mapping-lock waiter exited before acquiring the lock\n' >&2
  exit 1
}
(
  smoke_tmux wait-for -L "$mapping_lock_name"
  : >"$mapping_lock_contender_ready"
  smoke_tmux wait-for -U "$mapping_lock_name"
) &
mapping_lock_contender=$!
sleep 0.2
[ ! -e "$mapping_lock_contender_ready" ] || {
  wait "$mapping_lock_contender" 2>/dev/null || true
  printf 'terminated mapping-lock waiter unlocked another holder\n' >&2
  exit 1
}
smoke_tmux wait-for -U "$mapping_lock_name"
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && kill -0 "$mapping_lock_waiter" 2>/dev/null; do sleep 0.01; done
if kill -0 "$mapping_lock_waiter" 2>/dev/null; then
  kill -KILL "$mapping_lock_waiter" 2>/dev/null || true
  kill -KILL "$mapping_lock_contender" 2>/dev/null || true
  wait "$mapping_lock_waiter" 2>/dev/null || true
  wait "$mapping_lock_contender" 2>/dev/null || true
  printf 'signaled sync mapping-lock waiter did not exit after acquisition\n' >&2
  exit 1
fi
if wait "$mapping_lock_waiter"; then
  kill -KILL "$mapping_lock_contender" 2>/dev/null || true
  wait "$mapping_lock_contender" 2>/dev/null || true
  printf 'signaled sync mapping-lock waiter exited successfully\n' >&2
  exit 1
fi
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -e "$mapping_lock_contender_ready" ]; do sleep 0.01; done
[ -e "$mapping_lock_contender_ready" ] || {
  kill -KILL "$mapping_lock_contender" 2>/dev/null || true
  wait "$mapping_lock_contender" 2>/dev/null || true
  printf 'mapping-lock successor did not acquire after holder release\n' >&2
  exit 1
}
wait "$mapping_lock_contender"
rm -f "$mapping_lock_contender_ready"

seed_signal_name="seed-signal-client"
seed_signal_tty="/dev/ttys198"
seed_signal_pane="%999"
seed_signal_pane_tty="/dev/ttys199"
seed_signal_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$seed_signal_name" | shasum -a 256 | awk '{print $1}')"
seed_signal_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$seed_signal_tty" | shasum -a 256 | awk '{print $1}')"
seed_signal_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$seed_signal_pane" | shasum -a 256 | awk '{print $1}')"
seed_lock_ready="$tmp_dir/seed-lock.ready"
seed_lock_hold="$tmp_dir/seed-lock.hold"
: >"$seed_lock_hold"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$seed_signal_pane" \
IBUDO_TMUX_LOCK_READY_FILE="$seed_lock_ready" \
IBUDO_TMUX_LOCK_HOLD_FILE="$seed_lock_hold" \
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-plugin" \
IBUDO_WORKSPACE_ID="workspace-plugin" \
IBUDO_WORKSPACE_TAB_ID="tab-signal" \
IBUDO_PANE_ID="pane-signal" \
IBUDO_TMUX_CLIENT_NAME="$seed_signal_name" \
IBUDO_TMUX_CLIENT_TTY="$seed_signal_tty" \
IBUDO_TMUX_SESSION_ID="$tmux_session" \
IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$seed_signal_pane" \
IBUDO_TMUX_PANE_TTY="$seed_signal_pane_tty" \
"$plugin" __seed "" global >/dev/null 2>&1 &
seed_holder=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$seed_lock_ready" ]; do sleep 0.01; done
[ "$(cat "$seed_lock_ready" 2>/dev/null || true)" = "$seed_signal_proof" ] || {
  printf 'seed process did not acquire its real mapping lock\n' >&2
  exit 1
}
kill -TERM "$seed_holder"
sleep 0.2
if kill -0 "$seed_holder" 2>/dev/null; then
  kill -KILL "$seed_holder" 2>/dev/null || true
  wait "$seed_holder" 2>/dev/null || true
  printf 'signaled seed lock holder continued after releasing its lock\n' >&2
  exit 1
fi
if wait "$seed_holder"; then
  printf 'signaled seed lock holder exited successfully\n' >&2
  exit 1
fi
[ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$seed_signal_proof-epoch")" ] || {
  printf 'signaled seed lock holder published a partial epoch\n' >&2
  exit 1
}
rm -f "$seed_lock_hold" "$seed_lock_ready"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$seed_signal_pane" \
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID="boot-plugin" \
IBUDO_WORKSPACE_ID="workspace-plugin" \
IBUDO_WORKSPACE_TAB_ID="tab-signal" \
IBUDO_PANE_ID="pane-signal" \
IBUDO_TMUX_CLIENT_NAME="$seed_signal_name" \
IBUDO_TMUX_CLIENT_TTY="$seed_signal_tty" \
IBUDO_TMUX_SESSION_ID="$tmux_session" \
IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$seed_signal_pane" \
IBUDO_TMUX_PANE_TTY="$seed_signal_pane_tty" \
"$plugin" __seed "" global
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$seed_signal_proof-epoch")" ] || {
  printf 'seed could not reacquire mapping lock after holder termination\n' >&2
  exit 1
}
for proof in "$seed_signal_proof" "$seed_signal_tty_proof" "$seed_signal_pane_proof"; do
  clear_client_mapping "$proof"
done
smoke_tmux set-option -gu "@ibudo-tmux-pane-$seed_signal_pane_proof-client" 2>/dev/null || true
remaining_clients="$(smoke_tmux show-options -gqv @ibudo-tmux-clients | tr ',' '\n' | awk -v proof="$seed_signal_proof" '$0 != proof && NF' | paste -sd, -)"
smoke_tmux set-option -gq @ibudo-tmux-clients "$remaining_clients"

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
IBUDO_TMUX_CURRENT_IDENTITY=1 \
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
IBUDO_TMUX_CURRENT_IDENTITY=1 \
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
IBUDO_TMUX_CURRENT_IDENTITY=1 \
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

native_session_facts="$(smoke_tmux new-session -d -s native_hook_target -P -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' '/bin/sh')"
native_session_id="$(printf '%s\n' "$native_session_facts" | awk -F'|' '{print $1}')"
native_window_id="$(printf '%s\n' "$native_session_facts" | awk -F'|' '{print $2}')"
native_pane_id="$(printf '%s\n' "$native_session_facts" | awk -F'|' '{print $3}')"
native_pane_tty="$(printf '%s\n' "$native_session_facts" | awk -F'|' '{print $4}')"
installed_base="$(smoke_tmux show-options -gqv @ibudo-tmux-installed-hook-index-base)"
smoke_tmux set-hook -gu "client-active[$((installed_base + 1))]"
seed_client_mapping "$second_client_proof" pane-second "$second_client_name" "$second_client_tty" "$second_session" "$second_window" "$second_pane" "$second_pane_tty"
native_session_before="$(request_count)"
smoke_tmux switch-client -c "$second_client_name" -t native_hook_target
wait_for_lifecycle_pane_after "$native_session_before" tool_context.tmux.update pane-second
assert_lifecycle_after "$native_session_before" tool_context.tmux.update pane-second "$native_pane_id"

run_plugin_load
installed_base="$(smoke_tmux show-options -gqv @ibudo-tmux-installed-hook-index-base)"
smoke_tmux set-hook -gu "client-session-changed[$((installed_base + 2))]"
seed_client_mapping "$second_client_proof" pane-second "$second_client_name" "$second_client_tty" "$native_session_id" "$native_window_id" "$native_pane_id" "$native_pane_tty"
native_active_before="$(request_count)"
native_active_updates_before="$(lifecycle_pane_count tool_context.tmux.update pane-second)"
smoke_tmux switch-client -c "$second_client_name" -t smoke_two
deadline=$((SECONDS + 1))
while [ "$SECONDS" -le "$deadline" ] &&
  [ "$(lifecycle_pane_count tool_context.tmux.update pane-second)" = "$native_active_updates_before" ]; do
  sleep 0.05
done
if [ "$(lifecycle_pane_count tool_context.tmux.update pane-second)" -gt "$native_active_updates_before" ]; then
  assert_lifecycle_after "$native_active_before" tool_context.tmux.update pane-second "$second_pane"
else
  native_active_command="$(installed_hook_command global client-active)"
  printf '%s\n' "$native_active_command" | grep -F 'IBUDO_TMUX_HOOK_CLIENT=#{q:hook_client}' >/dev/null || {
    printf 'stored client-active command lost native hook_client format\n' >&2
    exit 1
  }
  printf '%s\n' "$native_active_command" | grep -F 'IBUDO_TMUX_CLIENT_NAME=#{q:client_name}' >/dev/null || {
    printf 'stored client-active command lost native client_name format\n' >&2
    exit 1
  }
  printf '%s\n' "$native_active_command" | grep -F 'IBUDO_TMUX_CLIENT_PROOF' >/dev/null && {
    printf 'stored client-active command injected a client proof\n' >&2
    exit 1
  }
fi
run_plugin_load

seed_client_mapping "$client_proof" pane-plugin "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
seed_client_mapping "$second_client_proof" pane-second "$second_client_name" "$second_client_tty" "$second_session" "$second_window" "$second_pane" "$second_pane_tty"
client_precedence_old_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
client_precedence_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$second_pane" \
IBUDO_TMUX_HOOK_SCOPE=client \
IBUDO_TMUX_HOOK_CLIENT="$tmux_client_name" \
IBUDO_TMUX_CLIENT_NAME="$second_client_name" \
IBUDO_TMUX_CLIENT_TTY="$second_client_tty" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" \
IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_SESSION_ID="$second_session" \
IBUDO_TMUX_WINDOW_ID="$second_window" \
IBUDO_TMUX_PANE_ID="$second_pane" \
IBUDO_TMUX_PANE_TTY="$second_pane_tty" \
  "$sync_script" update
assert_lifecycle_after "$client_precedence_before" tool_context.tmux.update pane-second "$second_pane"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")" = "$client_precedence_old_epoch" ] || {
  printf 'hook_client overrode differing native client_name\n' >&2
  exit 1
}

[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$second_client_proof-socket")" ] || {
  printf 'client-detached hook cleared second client mapping\n' >&2
  exit 1
}
seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
smoke_tmux set-option -gq @ibudo-tmux-clients "$client_proof,$second_client_proof"

seed_client_mapping "$client_proof" "pane-plugin" "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
replacement_pane_facts="$(smoke_tmux split-window -d -P -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' -t "$tmux_pane" '/bin/sh')"
replacement_session="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $1}')"
replacement_window="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $2}')"
replacement_pane="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $3}')"
replacement_pane_tty="$(printf '%s\n' "$replacement_pane_facts" | awk -F'|' '{print $4}')"
smoke_tmux select-pane -t "$tmux_pane"
sleep 3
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
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$replacement_pane" "$heartbeat_script" tick "$client_proof" "$replacement_lease" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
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
  TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane_for_proof" "$heartbeat_script" tick "$proof" "$lease" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$proof-epoch")"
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
assert_lifecycle_after "$window_hook_client_before" tool_context.tmux.update pane-window-wrong "$replacement_pane"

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
assert_lifecycle_after "$session_hook_client_before" tool_context.tmux.update pane-session-wrong "$replacement_pane"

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
sleep 3
before_stale_tick_count="$(lifecycle_pane_count tool_context.tmux.heartbeat pane-plugin)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "stale-lease-smoke" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
[ "$(lifecycle_pane_count tool_context.tmux.heartbeat pane-plugin)" = "$before_stale_tick_count" ] || {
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
unregister_result="$tmp_dir/unregister.result"
: >"$unregister_result"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$replacement_pane" \
IBUDO_TMUX_RESULT_FILE="$unregister_result" \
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
  printf 'expected at least %s requests for tool_context.tmux.unregister, result=%s\n' \
    "$expected_unregisters" "$(cat "$unregister_result")" >&2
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

client_proof="$second_client_proof"
tmux_client_name="$second_client_name"
tmux_client_tty="$second_client_tty"
tmux_session="$second_session"
tmux_window="$second_window"
tmux_pane="$second_pane"
tmux_pane_tty="$second_pane_tty"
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
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-primary" "$client_proof"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-epoch" "$(printf '%s' "$client_proof|endpoint-recovery" | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-registered-epoch" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"

kill "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
server_pid=""
rm -f "$socket_path"
smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 99
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-failures-$client_proof" 0
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" "current-lease-smoke"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-epoch-$client_proof" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "current-lease-smoke" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" "current-lease-smoke"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "current-lease-smoke" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" "current-lease-smoke"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "current-lease-smoke" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = "off" ] || {
  printf 'heartbeat stayed active after repeated endpoint-unavailable results\n' >&2
  exit 1
}
recovery_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")"
[ -n "$recovery_lease" ] || {
  printf 'heartbeat failure threshold did not enter recovery\n' >&2
  exit 1
}
recovery_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" schedule "$client_proof" "$recovery_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")" = "$recovery_lease" ] || {
  printf 'duplicate recovery schedule replaced the active lease\n' >&2
  exit 1
}
recovery_delay="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-next-delay-$client_proof")"
[ "$recovery_delay" -le 15 ] || {
  printf 'recovery retry exceeded 15 seconds: %s\n' "$recovery_delay" >&2
  exit 1
}
committed_recovery_epoch="$recovery_epoch"
failed_recovery_lease="$recovery_lease"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" tick "$client_proof" "$failed_recovery_lease" "$committed_recovery_epoch"
retry_recovery_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")"
retry_recovery_delay="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-next-delay-$client_proof")"
failed_recovery_successor_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
[ "$failed_recovery_successor_epoch" != "$committed_recovery_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$committed_recovery_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-commit-pending")" = "$failed_recovery_successor_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-commit-backup-$client_proof-epoch")" = "$committed_recovery_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" = "$failed_recovery_successor_epoch" ] &&
  [ -n "$retry_recovery_lease" ] &&
  [ "$retry_recovery_lease" != "$failed_recovery_lease" ] &&
  [ "$retry_recovery_delay" -le 15 ] || {
  printf 'failed recovery did not retain the committed backup behind its published successor: committed=%s current=%s registered=%s pending=%s backup=%s active=%s recovery_epoch=%s old_lease=%s retry_lease=%s delay=%s\n' \
    "$committed_recovery_epoch" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-commit-pending")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-commit-backup-$client_proof-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" \
    "$failed_recovery_lease" "$retry_recovery_lease" "$retry_recovery_delay" >&2
  exit 1
}
assert_binding_identity "$client_proof" "$tmux_pane" pane-plugin "$committed_recovery_epoch"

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
resume_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" tick "$client_proof" \
  "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")" \
  "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")"
wait_for_lifecycle_count tool_context.tmux.register "$resume_expected_registers"
assert_lifecycle_after "$before_resume_count" tool_context.tmux.register pane-process "$tmux_pane"
ruby -rjson -e '
  requests = File.readlines(ARGV.fetch(0), chomp: true).drop(ARGV.fetch(1).to_i).map { |line| JSON.parse(line) }
  register = requests.find { |request| request.dig("intent", "kind") == "tool_context.tmux.register" }
  recovery = register&.dig("intent", "payload", "recovery")
  abort("missing recovery metadata") unless recovery
  abort("unexpected recovery reason") unless recovery["reason"] == "endpoint_unavailable"
  abort("unexpected recovery attempt") unless recovery["attempt"] == 2
  abort("unexpected recovery epoch") unless recovery["binding_epoch"] == ARGV.fetch(2)
  abort("unexpected suspended recovery") unless recovery["was_suspended"] == false
' "$capture_path" "$before_resume_count" "$failed_recovery_successor_epoch"
recovered_recovery_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
[ "$recovered_recovery_epoch" != "$committed_recovery_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$recovered_recovery_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = off ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_proof")" = registered ] || {
  printf 'ready endpoint did not atomically commit the recovery successor: base=%s successor=%s registered=%s active=%s state=%s\n' \
    "$committed_recovery_epoch" "$recovered_recovery_epoch" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_proof")" >&2
  exit 1
}
deadline=$((SECONDS + 5))
resume_lease=""
while [ "$SECONDS" -le "$deadline" ]; do
  resume_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")"
  [ -n "$resume_lease" ] && break
  sleep 0.1
done
[ -n "$resume_lease" ] || {
  printf 'recovery did not resume heartbeat lease after endpoint recovery\n' >&2
  exit 1
}
before_resume_count="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" "$heartbeat_script" tick "$client_proof" "$resume_lease" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
assert_lifecycle_after "$before_resume_count" tool_context.tmux.heartbeat pane-process -

rebound_socket_path="$tmp_dir/rebound-control.sock"
ruby -rsocket -rjson -rtimeout -e '
  socket_path = ARGV.fetch(0)
  capture_path = ARGV.fetch(1)
  File.unlink(socket_path) if File.exist?(socket_path)
  server = UNIXServer.new(socket_path)
  begin
    loop do
      client = Timeout.timeout(30) { server.accept }
      request = JSON.parse(client.read)
      File.open(capture_path, "a") { |file| file.puts(JSON.generate(request)) }
      response = if request.dig("intent", "kind") == "context.current"
        { "ok" => true, "schema_version" => 1, "request_id" => request["request_id"], "data" => { "context_generation" => 9 } }
      else
        { "ok" => true, "schema_version" => 1, "request_id" => request["request_id"], "data" => {} }
      end
      client.write(JSON.generate(response))
      client.close
    end
  rescue Timeout::Error
  end
  server.close
' "$rebound_socket_path" "$capture_path" &
rebound_server_pid=$!
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && [ ! -S "$rebound_socket_path" ]; do sleep 0.01; done
[ -S "$rebound_socket_path" ] || {
  printf 'expected rebound local-control socket\n' >&2
  exit 1
}
smoke_tmux new-session -d -s recovery_route '/bin/sh'
previous_clients="$tmp_dir/recovery-route-previous.txt"
smoke_tmux list-clients -F '#{client_name}' >"$previous_clients"
(
  ruby -rpty -e '
    env = {
      "TERM" => "xterm-256color",
      "IBUDO_SOCKET_PATH" => ARGV.fetch(1),
      "IBUDO_APP_BOOT_ID" => "boot-rebound",
      "IBUDO_WORKSPACE_ID" => "workspace-rebound",
      "IBUDO_WORKSPACE_TAB_ID" => "tab-rebound",
      "IBUDO_PANE_ID" => "pane-rebound"
    }
    PTY.spawn(env, "tmux", "-f", "/dev/null", "-L", ARGV.fetch(0), "attach-session", "-t", "recovery_route") do |reader, _writer, pid|
      Thread.new do
        begin
          reader.read
        rescue Errno::EIO
        end
      end
      sleep 300
      Process.kill("TERM", pid) rescue nil
    end
  ' "$tmux_socket" "$rebound_socket_path"
) >/dev/null 2>&1 &
tmux_client_pid_recovery=$!
deadline=$((SECONDS + 5))
rebound_client_name=""
while [ "$SECONDS" -le "$deadline" ]; do
  rebound_client_name="$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fxv -f "$previous_clients" | sed -n '1p' || true)"
  [ -n "$rebound_client_name" ] && break
  sleep 0.05
done
[ -n "$rebound_client_name" ] || {
  printf 'expected rebound attached tmux client\n' >&2
  exit 1
}
rebound_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$rebound_client_name" '$1 == client { print $2; exit }')"
rebound_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$rebound_client_name" | shasum -a 256 | awk '{print $1}')"
rebound_facts="$(smoke_tmux list-panes -t recovery_route -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' | sed -n '1p')"
rebound_session="$(printf '%s\n' "$rebound_facts" | awk -F'|' '{print $1}')"
rebound_window="$(printf '%s\n' "$rebound_facts" | awk -F'|' '{print $2}')"
rebound_pane="$(printf '%s\n' "$rebound_facts" | awk -F'|' '{print $3}')"
rebound_pane_tty="$(printf '%s\n' "$rebound_facts" | awk -F'|' '{print $4}')"
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$rebound_proof-epoch")" ]; do sleep 0.05; done
rebound_seed_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$rebound_proof-epoch")"
[ -n "$rebound_seed_epoch" ] || {
  printf 'rebound client hook did not publish a binding\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$rebound_pane" "$recovery_script" cancel "$rebound_proof" "$rebound_seed_epoch"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$rebound_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$rebound_proof" 2>/dev/null || true
stale_route_epoch="$(printf '%s' "$rebound_proof|stale-app-route" | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq "@ibudo-tmux-client-$rebound_proof-socket" "$socket_path"
smoke_tmux set-option -gq "@ibudo-tmux-client-$rebound_proof-app-boot" boot-plugin
smoke_tmux set-option -gq "@ibudo-tmux-client-$rebound_proof-workspace" workspace-plugin
smoke_tmux set-option -gq "@ibudo-tmux-client-$rebound_proof-workspace-tab" tab-plugin
smoke_tmux set-option -gq "@ibudo-tmux-client-$rebound_proof-pane" pane-plugin
smoke_tmux set-option -gq "@ibudo-tmux-client-$rebound_proof-epoch" "$stale_route_epoch"
smoke_tmux set-option -gq "@ibudo-tmux-client-$rebound_proof-registered-epoch" "$stale_route_epoch"
rebound_before="$(request_count)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$rebound_pane" \
  "$recovery_script" wake "$rebound_proof" "$stale_route_epoch"
rebound_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$rebound_proof")"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$rebound_pane" \
  "$recovery_script" tick "$rebound_proof" "$rebound_lease" "$stale_route_epoch"
rebound_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$rebound_proof-epoch")"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$rebound_proof-socket")" = "$rebound_socket_path" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$rebound_proof-app-boot")" = boot-rebound ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$rebound_proof-pane")" = pane-rebound ] &&
  [ "$rebound_epoch" != "$stale_route_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$rebound_proof-registered-epoch")" = "$rebound_epoch" ] || {
  printf 'recovery did not atomically adopt the attached client current app route\n' >&2
  exit 1
}
ruby -rjson -e '
  requests = File.readlines(ARGV.fetch(0), chomp: true).drop(ARGV.fetch(1).to_i).map { |line| JSON.parse(line) }
  request = requests.find { |item| item.dig("intent", "kind") == "tool_context.tmux.register" }
  abort("missing rebound register") unless request
  abort("rebound register used stale boot") unless request.dig("address", "app_boot_id") == "boot-rebound"
  abort("rebound register used stale pane") unless request.dig("address", "pane") == "pane:pane-rebound"
' "$capture_path" "$rebound_before"
smoke_tmux detach-client -t "$rebound_client_name" 2>/dev/null || true
kill "$tmux_client_pid_recovery" 2>/dev/null || true
wait "$tmux_client_pid_recovery" 2>/dev/null || true
tmux_client_pid_recovery=""
kill "$rebound_server_pid" 2>/dev/null || true
wait "$rebound_server_pid" 2>/dev/null || true
rebound_server_pid=""
rm -f "$rebound_socket_path"

recovery_test_proof="$client_proof"
recovery_pane="$tmux_pane"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$recovery_pane" \
  "$recovery_script" cancel "$recovery_test_proof"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$recovery_test_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$recovery_test_proof" 2>/dev/null || true
stored_tmux_pid="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-tmux-pid")"
smoke_tmux set-option -gq "@ibudo-tmux-client-$recovery_test_proof-tmux-pid" 999999
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$recovery_pane" \
  "$recovery_script" schedule "$recovery_test_proof" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$recovery_test_proof")" = suspended ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$recovery_test_proof")" = off ] || {
    printf 'wrong-server recovery identity did not suspend\n' >&2
    exit 1
  }
smoke_tmux set-option -gq "@ibudo-tmux-client-$recovery_test_proof-tmux-pid" "$stored_tmux_pid"
stored_tmux_pane="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-tmux-pane")"
smoke_tmux set-option -gq "@ibudo-tmux-client-$recovery_test_proof-tmux-pane" malformed
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$recovery_pane" \
  "$recovery_script" schedule "$recovery_test_proof" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$recovery_test_proof")" = suspended ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$recovery_test_proof")" = off ] || {
    printf 'malformed recovery identity did not suspend\n' >&2
    exit 1
  }
smoke_tmux set-option -gq "@ibudo-tmux-client-$recovery_test_proof-tmux-pane" "$stored_tmux_pane"
stored_client_name="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-name")"
smoke_tmux set-option -gq "@ibudo-tmux-client-$recovery_test_proof-name" detached-client
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$recovery_pane" \
  "$recovery_script" schedule "$recovery_test_proof" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$recovery_test_proof")" = suspended ] || {
  printf 'detached producer did not suspend recovery: state=%s active=%s epoch=%s\n' \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$recovery_test_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$recovery_test_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")" >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-client-$recovery_test_proof-name" "$stored_client_name"
attach_wake_before="$(request_count)"
attach_wake_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")"
attach_wake_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$recovery_pane" \
  "$recovery_script" wake "$recovery_test_proof" "$attach_wake_epoch"
wait_for_lifecycle_count tool_context.tmux.register "$attach_wake_registers"
ruby -rjson -e '
  requests = File.readlines(ARGV.fetch(0), chomp: true).drop(ARGV.fetch(1).to_i).map { |line| JSON.parse(line) }
  register = requests.find { |request| request.dig("intent", "kind") == "tool_context.tmux.register" }
  recovery = register&.dig("intent", "payload", "recovery")
  abort("missing suspended recovery metadata") unless recovery
  abort("unexpected suspended recovery reason") unless recovery["reason"] == "route_unavailable"
  abort("unexpected suspended recovery attempt") unless recovery["attempt"] == 1
  abort("unexpected suspended recovery epoch") unless recovery["binding_epoch"] == ARGV.fetch(2)
  abort("recovery did not retain suspended state") unless recovery["was_suspended"] == true
' "$capture_path" "$attach_wake_before" "$attach_wake_epoch"
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$recovery_test_proof")" = registered ] && break
  sleep 0.1
done
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$recovery_test_proof")" = registered ] || {
  printf 'attach wake was not acknowledged\n' >&2
  exit 1
}

TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$recovery_pane" \
  "$recovery_script" cancel "$recovery_test_proof"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$recovery_test_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$recovery_test_proof" 2>/dev/null || true
smoke_tmux new-session -d -s recovery_moved '/bin/sh'
moved_pane="$(smoke_tmux list-panes -t recovery_moved -F '#{pane_id}' | sed -n '1p')"
installed_base="$(smoke_tmux show-options -gqv @ibudo-tmux-installed-hook-index-base)"
smoke_tmux set-hook -gu "client-active[$((installed_base + 1))]"
smoke_tmux set-hook -gu "client-session-changed[$((installed_base + 2))]"
smoke_tmux switch-client -c "$tmux_client_name" -t recovery_moved
moved_before="$(request_count)"
moved_old_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")"
moved_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$moved_pane" \
  "$recovery_script" wake "$recovery_test_proof" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")"
wait_for_lifecycle_count tool_context.tmux.register "$moved_registers"
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  moved_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")"
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-tmux-pane")" = "$moved_pane" ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-registered-epoch")" = "$moved_epoch" ] && break
  sleep 0.05
done
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-tmux-pane")" = "$moved_pane" ] || {
  printf 'lost-event recovery did not publish the client current pane\n' >&2
  exit 1
}
[ "$moved_epoch" != "$moved_old_epoch" ] || {
  printf 'recovery route refresh reused the pre-movement epoch\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$moved_pane" \
  "$sync_script" update "$recovery_test_proof" "$moved_old_epoch"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$moved_pane" \
  "$unregister_script" run "$recovery_test_proof" "$moved_old_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-epoch")" = "$moved_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$recovery_test_proof-tmux-pane")" = "$moved_pane" ] || {
    printf 'pre-recovery queued work mutated the refreshed binding\n' >&2
    exit 1
  }
assert_lifecycle_after "$moved_before" tool_context.tmux.register pane-process "$moved_pane"
tmux_pane="$moved_pane"
run_plugin_load

smoke_tmux set-option -gq @ibudo-tmux-recovery-seconds 15
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
stale_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$stale_epoch"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" schedule "$client_proof" "$stale_epoch"
stale_recovery_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")"
offline_recovery_socket="$tmp_dir/recovery-epoch-offline.sock"
set_owned_mapping_field "$client_proof" socket "$offline_recovery_socket"
invoke_installed_hook global client-active "$client_proof"
deadline=$((SECONDS + 20))
while [ "$SECONDS" -le "$deadline" ]; do
  current_recovery_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
  [ "$current_recovery_epoch" != "$stale_epoch" ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$current_recovery_epoch" ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = off ] && break
  sleep 0.05
done
[ "$current_recovery_epoch" != "$stale_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$current_recovery_epoch" ] || {
    printf 'hook epoch refresh did not adopt and register the attached client route: stale_epoch=%s current_epoch=%s stale_lease=%s active=%s state=%s registered=%s\n' \
      "$stale_epoch" "$current_recovery_epoch" "$stale_recovery_lease" \
      "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" \
      "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_proof")" \
      "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" >&2
    exit 1
  }
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" tick "$client_proof" "$stale_recovery_lease" "$stale_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")" = "$current_recovery_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$current_recovery_epoch" ] || {
  printf 'stale recovery tick replaced the adopted current route\n' >&2
  exit 1
}

queued_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" IBUDO_TMUX_CLIENT_PROOF="$client_proof" \
  "$sync_script" update
current_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
stale_update_count="$(lifecycle_count tool_context.tmux.update)"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$sync_script" update "$client_proof" "$queued_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")" = "$current_epoch" ] &&
  [ "$(lifecycle_count tool_context.tmux.update)" = "$stale_update_count" ] || {
    printf 'delayed stale update replaced a newer route\n' >&2
    exit 1
  }
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$unregister_script" run "$client_proof" "$queued_epoch"
[ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-socket")" ] || {
  printf 'delayed stale detach unregistered a reattached epoch\n' >&2
  exit 1
}

recovery_lock_ready="$tmp_dir/recovery-lock.ready"
recovery_lock_hold="$tmp_dir/recovery-lock.hold"
: >"$recovery_lock_hold"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
IBUDO_TMUX_LOCK_READY_FILE="$recovery_lock_ready" \
IBUDO_TMUX_LOCK_HOLD_FILE="$recovery_lock_hold" \
  "$recovery_script" cancel "$client_proof" "$current_epoch" >/dev/null 2>&1 &
recovery_holder=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$recovery_lock_ready" ]; do sleep 0.01; done
[ "$(cat "$recovery_lock_ready" 2>/dev/null || true)" = "ibudo-tmux-recovery-$client_proof" ] || {
  printf 'recovery process did not acquire its real lock\n' >&2
  exit 1
}
kill -TERM "$recovery_holder"
if wait "$recovery_holder"; then
  printf 'signaled recovery lock holder exited successfully\n' >&2
  exit 1
fi
rm -f "$recovery_lock_hold" "$recovery_lock_ready"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$current_epoch" >/dev/null 2>&1 &
recovery_successor=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && kill -0 "$recovery_successor" 2>/dev/null; do sleep 0.01; done
if kill -0 "$recovery_successor" 2>/dev/null; then
  kill -KILL "$recovery_successor" 2>/dev/null || true
  wait "$recovery_successor" 2>/dev/null || true
  printf 'recovery successor could not acquire the released real lock\n' >&2
  exit 1
fi
wait "$recovery_successor"

enqueue_fake_dir="$tmp_dir/enqueue-fake-bin"
enqueue_fake_log="$tmp_dir/enqueue-fake.log"
mkdir -p "$enqueue_fake_dir"
cat >"$enqueue_fake_dir/tmux" <<'ENQUEUE_TMUX'
#!/bin/sh
if [ "$1" = run-shell ]; then
  printf '%s\n' "$*" >>"$SMOKE_ENQUEUE_LOG"
  exit 1
fi
exec "$SMOKE_REAL_TMUX" "$@"
ENQUEUE_TMUX
chmod +x "$enqueue_fake_dir/tmux"
real_tmux="$(command -v tmux)"
enqueue_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq "@ibudo-tmux-recovery-active-$client_proof" off
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true
for interval_and_expected in invalid:10 999999:300; do
  interval="${interval_and_expected%%:*}"
  expected_interval="${interval_and_expected#*:}"
  smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds "$interval"
  PATH="$enqueue_fake_dir:$PATH" SMOKE_REAL_TMUX="$real_tmux" SMOKE_ENQUEUE_LOG="$enqueue_fake_log" \
  TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
    "$heartbeat_script" schedule "$client_proof" "$enqueue_epoch"
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = off ] &&
    [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")" ] &&
    [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")" ] || {
    printf 'failed heartbeat enqueue retained its lease owner: interval=%s active=%s lease=%s epoch=%s log=%s\n' \
      "$interval" \
      "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" \
      "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")" \
      "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")" \
      "$(tail -1 "$enqueue_fake_log" 2>/dev/null || true)" >&2
    exit 1
  }
  tail -1 "$enqueue_fake_log" | grep -F -- "-d $expected_interval" >/dev/null || {
    printf 'heartbeat interval %s was not clamped to %s\n' "$interval" "$expected_interval" >&2
    exit 1
  }
done
smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 99
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$heartbeat_script" schedule "$client_proof" "$enqueue_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = on ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")" = "$enqueue_epoch" ] || {
  printf 'heartbeat could not schedule after enqueue failure\n' >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true

schedule_ready="$tmp_dir/schedule.ready"
schedule_hold="$tmp_dir/schedule.hold"
: >"$schedule_hold"
IBUDO_TMUX_SCHEDULE_READY_FILE="$schedule_ready" IBUDO_TMUX_SCHEDULE_HOLD_FILE="$schedule_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$heartbeat_script" schedule "$client_proof" "$enqueue_epoch" >/dev/null 2>&1 &
schedule_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$schedule_ready" ]; do sleep 0.01; done
[ "$(cat "$schedule_ready" 2>/dev/null || true)" = heartbeat ] || {
  printf 'heartbeat scheduling gate was not reached\n' >&2
  exit 1
}
kill -TERM "$schedule_pid"
if wait "$schedule_pid"; then
  printf 'signaled heartbeat scheduler exited successfully\n' >&2
  exit 1
fi
rm -f "$schedule_hold" "$schedule_ready"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = off ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")" ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")" ] || {
  printf 'signaled heartbeat scheduler stranded a lease owner\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$heartbeat_script" schedule "$client_proof" "$enqueue_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = on ] || {
  printf 'heartbeat could not schedule after scheduler termination\n' >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true

recovery_schedule_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
: >"$schedule_hold"
IBUDO_TMUX_SCHEDULE_READY_FILE="$schedule_ready" IBUDO_TMUX_SCHEDULE_HOLD_FILE="$schedule_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" schedule "$client_proof" "$recovery_schedule_epoch" >/dev/null 2>&1 &
schedule_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$schedule_ready" ]; do sleep 0.01; done
[ "$(cat "$schedule_ready" 2>/dev/null || true)" = recovery ] || {
  printf 'recovery scheduling gate was not reached\n' >&2
  exit 1
}
kill -TERM "$schedule_pid"
if wait "$schedule_pid"; then
  printf 'signaled recovery scheduler exited successfully\n' >&2
  exit 1
fi
rm -f "$schedule_hold" "$schedule_ready"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = off ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")" ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" ] || {
  printf 'signaled recovery scheduler stranded a lease owner\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" schedule "$client_proof" "$recovery_schedule_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] || {
  printf 'recovery could not schedule after scheduler termination\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$recovery_schedule_epoch"

gate_helper="$tmp_dir/gate-helper"
cat >"$gate_helper" <<'GATE_HELPER'
#!/bin/sh
printf 'ready\n' >"$SMOKE_GATE_READY"
while [ -e "$SMOKE_GATE_HOLD" ]; do sleep 0.01; done
[ -n "${IBUDO_TMUX_STATUS_FILE:-}" ] && printf 'ok' >"$IBUDO_TMUX_STATUS_FILE"
GATE_HELPER
chmod +x "$gate_helper"
status_tmp_dir="$tmp_dir/status-files"
mkdir -p "$status_tmp_dir"
saved_helper="$(smoke_tmux show-options -gqv @ibudo-tmux-helper)"

overlap_client_facts="$(smoke_tmux list-clients -F '#{client_name}|#{session_id}|#{window_id}|#{pane_id}' |
  awk -F'|' -v client="$tmux_client_name" '$1 == client { print $2 "|" $3 "|" $4; exit }')"
tmux_session="$(printf '%s\n' "$overlap_client_facts" | awk -F'|' '{print $1}')"
tmux_window="$(printf '%s\n' "$overlap_client_facts" | awk -F'|' '{print $2}')"
tmux_pane="$(printf '%s\n' "$overlap_client_facts" | awk -F'|' '{print $3}')"
tmux_pane_tty="$(smoke_tmux display-message -p -t "$tmux_pane" '#{pane_tty}')"
coalesced_pane_facts="$(smoke_tmux split-window -d -P -F '#{session_id}|#{window_id}|#{pane_id}|#{pane_tty}' -t "$tmux_pane" '/bin/sh')"
coalesced_session="$(printf '%s\n' "$coalesced_pane_facts" | awk -F'|' '{print $1}')"
coalesced_window="$(printf '%s\n' "$coalesced_pane_facts" | awk -F'|' '{print $2}')"
coalesced_pane="$(printf '%s\n' "$coalesced_pane_facts" | awk -F'|' '{print $3}')"
coalesced_pane_tty="$(printf '%s\n' "$coalesced_pane_facts" | awk -F'|' '{print $4}')"
installed_base="$(smoke_tmux show-options -gqv @ibudo-tmux-installed-hook-index-base)"
pane_change_hook="$(installed_hook_command window window-pane-changed)"
smoke_tmux set-hook -gu "window-pane-changed[$((installed_base + 7))]"
smoke_tmux select-pane -t "$tmux_pane"
overlap_owned_proofs="$(smoke_tmux show-options -g |
  awk -v primary="$client_proof" '
    $1 ~ /^@ibudo-tmux-client-/ && $1 ~ /-primary$/ && $2 == primary {
      proof = $1
      sub(/^@ibudo-tmux-client-/, "", proof)
      sub(/-primary$/, "", proof)
      print proof
    }
  ')"
for overlap_owned_proof in $overlap_owned_proofs; do
  clear_client_mapping "$overlap_owned_proof"
done
seed_client_mapping "$client_proof" pane-process "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
overlap_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
uncommitted_stale_epoch="$(printf '%s' "$overlap_epoch|stale" | shasum -a 256 | awk '{print $1}')"
uncommitted_result="$tmp_dir/uncommitted-current.result"
: >"$uncommitted_result"
smoke_tmux set-option -gu "@ibudo-tmux-client-$client_proof-registered-epoch"
IBUDO_TMUX_RESULT_FILE="$uncommitted_result" IBUDO_TMUX_QUEUED_UPDATE=1 \
IBUDO_TMUX_HOOK_SCOPE=pane IBUDO_TMUX_HOOK_PANE="$tmux_pane" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
IBUDO_TMUX_SESSION_ID="$tmux_session" IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$tmux_pane" IBUDO_TMUX_PANE_TTY="$tmux_pane_tty" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$sync_script" update "$client_proof" "$uncommitted_stale_epoch" >/dev/null 2>&1
[ "$(cat "$uncommitted_result")" = stale-epoch ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-sync-pending")" ] || {
  printf 'uncommitted current mapping stranded a coalesced pending marker\n' >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-registered-epoch" "$overlap_epoch"
overlap_before="$(request_count)"
overlap_gate_ready="$tmp_dir/overlap-gate.ready"
overlap_gate_hold="$tmp_dir/overlap-gate.hold"
overlap_first_result="$tmp_dir/overlap-first.result"
overlap_stale_result="$tmp_dir/overlap-stale.result"
: >"$overlap_gate_hold"
: >"$overlap_first_result"
: >"$overlap_stale_result"
smoke_tmux set-option -gq @ibudo-tmux-helper "$gate_helper"
TMPDIR="$status_tmp_dir" SMOKE_GATE_READY="$overlap_gate_ready" SMOKE_GATE_HOLD="$overlap_gate_hold" \
IBUDO_TMUX_RESULT_FILE="$overlap_first_result" IBUDO_TMUX_QUEUED_UPDATE=1 \
IBUDO_TMUX_HOOK_SCOPE=pane IBUDO_TMUX_HOOK_PANE="$tmux_pane" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
IBUDO_TMUX_SESSION_ID="$tmux_session" IBUDO_TMUX_WINDOW_ID="$tmux_window" \
IBUDO_TMUX_PANE_ID="$tmux_pane" IBUDO_TMUX_PANE_TTY="$tmux_pane_tty" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$sync_script" update "$client_proof" "$overlap_epoch" >/dev/null 2>&1 &
overlap_first_pid=$!
deadline=$((SECONDS + 3))
while [ "$SECONDS" -le "$deadline" ]; do
  overlap_published_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
  [ -s "$overlap_gate_ready" ] && break
  sleep 0.01
done
[ -s "$overlap_gate_ready" ] && [ "$overlap_published_epoch" != "$overlap_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$overlap_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-commit-pending")" = "$overlap_published_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-commit-backup-$client_proof-epoch")" = "$overlap_epoch" ] || {
  printf 'overlapping update did not publish before its register gate\n' >&2
  exit 1
}
assert_binding_identity "$client_proof" "$tmux_pane" pane-process "$overlap_epoch"
smoke_tmux select-pane -t "$coalesced_pane"
IBUDO_TMUX_RESULT_FILE="$overlap_stale_result" IBUDO_TMUX_QUEUED_UPDATE=1 \
IBUDO_TMUX_HOOK_SCOPE=pane IBUDO_TMUX_HOOK_PANE="$coalesced_pane" \
IBUDO_TMUX_SOCKET_PATH="$tmux_socket_path" IBUDO_TMUX_SERVER_PID="$tmux_pid" \
IBUDO_TMUX_CLIENT_NAME="$tmux_client_name" IBUDO_TMUX_CLIENT_TTY="$tmux_client_tty" \
IBUDO_TMUX_SESSION_ID="$coalesced_session" IBUDO_TMUX_WINDOW_ID="$coalesced_window" \
IBUDO_TMUX_PANE_ID="$coalesced_pane" IBUDO_TMUX_PANE_TTY="$coalesced_pane_tty" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$coalesced_pane" \
  "$sync_script" update "$client_proof" "$overlap_epoch" >/dev/null 2>&1 &
overlap_stale_pid=$!
smoke_tmux set-option -gq @ibudo-tmux-helper "$saved_helper"
rm -f "$overlap_gate_hold"
wait "$overlap_first_pid"
wait "$overlap_stale_pid"
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  overlap_final_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-tmux-pane")" = "$coalesced_pane" ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$overlap_final_epoch" ] && break
  sleep 0.05
done
[ "$(cat "$overlap_first_result")" = ok ] && [ "$(cat "$overlap_stale_result")" = stale-epoch ] || {
  printf 'overlapping update did not reject its stale worker: first=%s stale=%s\n' \
    "$(cat "$overlap_first_result")" "$(cat "$overlap_stale_result")" >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-tmux-pane")" = "$coalesced_pane" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$overlap_final_epoch" ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-sync-pending")" ] || {
  printf 'overlapping update did not adopt current live placement: pane=%s expected=%s epoch=%s registered=%s pending=%s\n' \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-tmux-pane")" "$coalesced_pane" \
    "$overlap_final_epoch" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-sync-pending")" >&2
  exit 1
}
assert_binding_identity "$client_proof" "$coalesced_pane" pane-process
sleep 0.2
[ "$(request_count)" = "$((overlap_before + 2))" ] || {
  printf 'overlapping update was not bounded to one coalesced retry: before=%s after=%s\n' "$overlap_before" "$(request_count)" >&2
  exit 1
}
smoke_tmux set-hook -gw "window-pane-changed[$((installed_base + 7))]" "$pane_change_hook"
tmux_session="$coalesced_session"
tmux_window="$coalesced_window"
tmux_pane="$coalesced_pane"
tmux_pane_tty="$coalesced_pane_tty"

heartbeat_gate_ready="$tmp_dir/heartbeat-gate.ready"
heartbeat_gate_hold="$tmp_dir/heartbeat-gate.hold"
: >"$heartbeat_gate_hold"
heartbeat_gate_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq @ibudo-tmux-helper "$gate_helper"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" heartbeat-gate-lease
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-epoch-$client_proof" "$heartbeat_gate_epoch"
TMPDIR="$status_tmp_dir" SMOKE_GATE_READY="$heartbeat_gate_ready" SMOKE_GATE_HOLD="$heartbeat_gate_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$heartbeat_script" tick "$client_proof" heartbeat-gate-lease "$heartbeat_gate_epoch" >/dev/null 2>&1 &
heartbeat_gate_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$heartbeat_gate_ready" ]; do sleep 0.01; done
[ -s "$heartbeat_gate_ready" ] || {
  printf 'heartbeat continuation gate was not reached\n' >&2
  exit 1
}
kill -TERM "$heartbeat_gate_pid"
if wait "$heartbeat_gate_pid"; then
  printf 'signaled heartbeat tick exited successfully\n' >&2
  exit 1
fi
rm -f "$heartbeat_gate_hold" "$heartbeat_gate_ready"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = off ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")" ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")" ] || {
  printf 'signaled heartbeat tick left a phantom lease owner\n' >&2
  exit 1
}
[ -z "$(find "$status_tmp_dir" -type f -print -quit)" ] || {
  printf 'signaled heartbeat tick retained a status file\n' >&2
  exit 1
}
smoke_tmux set-option -gq @ibudo-tmux-helper "$saved_helper"
smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 99
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$heartbeat_script" schedule "$client_proof" "$heartbeat_gate_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")" = on ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")" = "$heartbeat_gate_epoch" ] || {
  printf 'heartbeat schedule did not recover after tick termination\n' >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true

stale_result_ready="$tmp_dir/recovery-stale-result.ready"
stale_result_hold="$tmp_dir/recovery-stale-result.hold"
: >"$stale_result_hold"
stale_result_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq @ibudo-tmux-helper "$gate_helper"
smoke_tmux set-option -gq "@ibudo-tmux-recovery-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-recovery-lease-$client_proof" recovery-stale-result-lease
smoke_tmux set-option -gq "@ibudo-tmux-recovery-epoch-$client_proof" "$stale_result_epoch"
TMPDIR="$status_tmp_dir" SMOKE_GATE_READY="$stale_result_ready" SMOKE_GATE_HOLD="$stale_result_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" tick "$client_proof" recovery-stale-result-lease "$stale_result_epoch" >/dev/null 2>&1 &
stale_result_pid=$!
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$stale_result_ready" ]; do sleep 0.01; done
[ -s "$stale_result_ready" ] || {
  printf 'stale-result recovery gate was not reached\n' >&2
  exit 1
}
stale_result_successor_epoch="$(printf '%s' "$client_proof|stale-result-successor" | shasum -a 256 | awk '{print $1}')"
smoke_tmux set-option -gq "@ibudo-tmux-client-$client_proof-epoch" "$stale_result_successor_epoch"
rm -f "$stale_result_hold"
wait "$stale_result_pid"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" = "$stale_result_successor_epoch" ] &&
  [ -n "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-next-delay-$client_proof")" = 15 ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" != "$stale_result_successor_epoch" ] || {
  printf 'stale sync completion stranded the current unacknowledged epoch: current=%s registered=%s active=%s lease=%s recovery_epoch=%s delay=%s state=%s\n' \
    "$stale_result_successor_epoch" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-next-delay-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_proof")" >&2
  exit 1
}
smoke_tmux set-option -gq @ibudo-tmux-helper "$saved_helper"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$stale_result_successor_epoch"

recovery_gate_ready="$tmp_dir/recovery-gate.ready"
recovery_gate_hold="$tmp_dir/recovery-gate.hold"
: >"$recovery_gate_hold"
recovery_gate_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq @ibudo-tmux-helper "$gate_helper"
smoke_tmux set-option -gq "@ibudo-tmux-recovery-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-recovery-lease-$client_proof" recovery-gate-lease
smoke_tmux set-option -gq "@ibudo-tmux-recovery-epoch-$client_proof" "$recovery_gate_epoch"
TMPDIR="$status_tmp_dir" SMOKE_GATE_READY="$recovery_gate_ready" SMOKE_GATE_HOLD="$recovery_gate_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" tick "$client_proof" recovery-gate-lease "$recovery_gate_epoch" >/dev/null 2>&1 &
recovery_gate_pid=$!
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$recovery_gate_ready" ]; do sleep 0.01; done
[ -s "$recovery_gate_ready" ] || {
  printf 'recovery continuation gate was not reached\n' >&2
  exit 1
}
kill -TERM "$recovery_gate_pid"
if wait "$recovery_gate_pid"; then
  printf 'signaled recovery tick exited successfully\n' >&2
  exit 1
fi
rm -f "$recovery_gate_hold" "$recovery_gate_ready"
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ]; do
  recovery_after_signal_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" = "$recovery_after_signal_epoch" ] && break
  sleep 0.05
done
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" = "$recovery_after_signal_epoch" ] || {
  printf 'signaled recovery tick left no live current-epoch handoff: current=%s registered=%s active=%s lease=%s recovery_epoch=%s state=%s\n' \
    "$recovery_after_signal_epoch" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_proof")" >&2
  exit 1
}
[ -z "$(find "$status_tmp_dir" -type f -print -quit)" ] || {
  printf 'signaled recovery tick retained a result or status file\n' >&2
  exit 1
}
smoke_tmux set-option -gq @ibudo-tmux-helper "$saved_helper"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$recovery_after_signal_epoch"

predictable_runner="$tmp_dir/predictable-runner"
cat >"$predictable_runner" <<'PREDICTABLE_RUNNER'
#!/bin/sh
printf '%s\n' "$$" >"$SMOKE_PID_FILE"
while [ -e "$SMOKE_PID_HOLD" ]; do sleep 0.01; done
exec "$@"
PREDICTABLE_RUNNER
chmod +x "$predictable_runner"
symlink_victim="$tmp_dir/status-victim"
printf 'guard\n' >"$symlink_victim"

sync_pid_file="$tmp_dir/predictable-sync.pid"
sync_pid_hold="$tmp_dir/predictable-sync.hold"
: >"$sync_pid_hold"
secure_sync_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
TMPDIR="$status_tmp_dir" SMOKE_PID_FILE="$sync_pid_file" SMOKE_PID_HOLD="$sync_pid_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$predictable_runner" "$sync_script" update "$client_proof" "$secure_sync_epoch" >/dev/null 2>&1 &
secure_sync_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$sync_pid_file" ]; do sleep 0.01; done
secure_sync_process="$(cat "$sync_pid_file")"
ln -s "$symlink_victim" "$status_tmp_dir/ibudo-tmux-sync-$secure_sync_process.status"
rm -f "$sync_pid_hold"
wait "$secure_sync_pid"
[ "$(cat "$symlink_victim")" = guard ] || {
  printf 'sync followed its former predictable status symlink\n' >&2
  exit 1
}
rm -f "$status_tmp_dir/ibudo-tmux-sync-$secure_sync_process.status"
secure_current_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$secure_current_epoch" ] || {
  printf 'secure sync status handshake did not acknowledge\n' >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true

heartbeat_pid_file="$tmp_dir/predictable-heartbeat.pid"
heartbeat_pid_hold="$tmp_dir/predictable-heartbeat.hold"
: >"$heartbeat_pid_hold"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" secure-heartbeat-lease
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-epoch-$client_proof" "$secure_current_epoch"
TMPDIR="$status_tmp_dir" SMOKE_PID_FILE="$heartbeat_pid_file" SMOKE_PID_HOLD="$heartbeat_pid_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$predictable_runner" "$heartbeat_script" tick "$client_proof" secure-heartbeat-lease "$secure_current_epoch" >/dev/null 2>&1 &
secure_heartbeat_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$heartbeat_pid_file" ]; do sleep 0.01; done
secure_heartbeat_process="$(cat "$heartbeat_pid_file")"
ln -s "$symlink_victim" "$status_tmp_dir/ibudo-tmux-heartbeat-$secure_heartbeat_process.status"
rm -f "$heartbeat_pid_hold"
wait "$secure_heartbeat_pid"
[ "$(cat "$symlink_victim")" = guard ] || {
  printf 'heartbeat followed its former predictable status symlink\n' >&2
  exit 1
}
rm -f "$status_tmp_dir/ibudo-tmux-heartbeat-$secure_heartbeat_process.status"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true

recovery_pid_file="$tmp_dir/predictable-recovery.pid"
recovery_pid_hold="$tmp_dir/predictable-recovery.hold"
: >"$recovery_pid_hold"
smoke_tmux set-option -gq "@ibudo-tmux-recovery-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-recovery-lease-$client_proof" secure-recovery-lease
smoke_tmux set-option -gq "@ibudo-tmux-recovery-epoch-$client_proof" "$secure_current_epoch"
TMPDIR="$status_tmp_dir" SMOKE_PID_FILE="$recovery_pid_file" SMOKE_PID_HOLD="$recovery_pid_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$predictable_runner" "$recovery_script" tick "$client_proof" secure-recovery-lease "$secure_current_epoch" >/dev/null 2>&1 &
secure_recovery_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$recovery_pid_file" ]; do sleep 0.01; done
secure_recovery_process="$(cat "$recovery_pid_file")"
ln -s "$symlink_victim" "$status_tmp_dir/ibudo-tmux-recovery-$secure_recovery_process.status"
rm -f "$recovery_pid_hold"
wait "$secure_recovery_pid"
[ "$(cat "$symlink_victim")" = guard ] || {
  printf 'recovery followed its former predictable result symlink\n' >&2
  exit 1
}
rm -f "$status_tmp_dir/ibudo-tmux-recovery-$secure_recovery_process.status"
[ -z "$(find "$status_tmp_dir" \( -type f -o -type l \) -print -quit)" ] || {
  printf 'secure handshake retained a temporary file\n' >&2
  exit 1
}
secure_current_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$secure_current_epoch"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true

helper_status_symlink="$tmp_dir/helper-status-symlink"
ln -s "$symlink_victim" "$helper_status_symlink"
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID=boot-plugin \
IBUDO_WORKSPACE_ID=workspace-plugin \
IBUDO_WORKSPACE_TAB_ID=tab-plugin \
IBUDO_PANE_ID=pane-plugin \
IBUDO_TMUX_STATUS_FILE="$helper_status_symlink" \
  "$helper" heartbeat >/dev/null 2>&1
[ "$(cat "$symlink_victim")" = guard ] || {
  printf 'helper followed a caller-provided status symlink\n' >&2
  exit 1
}

sync_gate_ready="$tmp_dir/sync-gate.ready"
sync_gate_hold="$tmp_dir/sync-gate.hold"
sync_offline_socket="$tmp_dir/sync-offline.sock"
: >"$sync_gate_hold"
smoke_tmux set-option -gq @ibudo-tmux-helper "$gate_helper"
set_owned_mapping_field "$client_proof" socket "$sync_offline_socket"
signal_epoch_before="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" sync-old-heartbeat
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-epoch-$client_proof" "$signal_epoch_before"
TMPDIR="$status_tmp_dir" SMOKE_GATE_READY="$sync_gate_ready" SMOKE_GATE_HOLD="$sync_gate_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$sync_script" update "$client_proof" "$signal_epoch_before" >/dev/null 2>&1 &
signaled_worker=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ]; do
  signal_published_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
  [ -s "$sync_gate_ready" ] && break
  sleep 0.01
done
[ -s "$sync_gate_ready" ] && [ "$signal_published_epoch" != "$signal_epoch_before" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$signal_epoch_before" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-commit-pending")" = "$signal_published_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-commit-backup-$client_proof-epoch")" = "$signal_epoch_before" ] || {
  printf 'sync continuation gate did not publish an unacknowledged successor: old=%s published=%s registered=%s pending=%s backup=%s\n' \
    "$signal_epoch_before" "$signal_published_epoch" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-commit-pending")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-commit-backup-$client_proof-epoch")" >&2
  exit 1
}
assert_binding_identity "$client_proof" "$tmux_pane" pane-process "$signal_epoch_before"
smoke_tmux set-option -gq @ibudo-tmux-helper "$saved_helper"
kill -TERM "$signaled_worker"
if wait "$signaled_worker"; then
  printf 'signaled mapping worker exited successfully\n' >&2
  exit 1
fi
rm -f "$sync_gate_hold" "$sync_gate_ready"
signal_epoch_after="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
sleep 0.2
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")" = "$signal_epoch_after" ] || {
  printf 'signaled mapping worker continued publication after termination\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" = "$signal_epoch_before" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-commit-pending")" = "$signal_epoch_after" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-commit-backup-$client_proof-epoch")" = "$signal_epoch_before" ] || {
  printf 'terminated sync lost its published successor or committed backup\n' >&2
  exit 1
}
assert_binding_identity "$client_proof" "$tmux_pane" pane-process "$signal_epoch_before"
signal_heartbeat_active="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$client_proof")"
signal_heartbeat_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")"
signal_heartbeat_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")"
if [ "$signal_heartbeat_active" = on ] &&
  { [ "$signal_heartbeat_lease" = sync-old-heartbeat ] || [ "$signal_heartbeat_epoch" != "$signal_epoch_after" ]; }; then
  printf 'signaled sync left the old heartbeat owner stranded: active=%s lease=%s heartbeat_epoch=%s published=%s registered=%s recovery=%s\n' \
    "$signal_heartbeat_active" \
    "$signal_heartbeat_lease" \
    "$signal_heartbeat_epoch" \
    "$signal_epoch_after" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" >&2
  exit 1
fi
deadline=$((SECONDS + 3))
while [ "$SECONDS" -le "$deadline" ]; do
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" = "$signal_epoch_after" ] && break
  sleep 0.05
done
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" = "$signal_epoch_after" ] || {
  printf 'signaled sync did not hand its published successor to recovery\n' >&2
  exit 1
}
set_owned_mapping_field "$client_proof" socket "$socket_path"
deadline=$((SECONDS + 4))
while [ "$SECONDS" -le "$deadline" ]; do
  signal_recovery_lease="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-lease-$client_proof")"
  signal_recovery_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")"
  signal_mapping_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
  signal_registered_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-registered-epoch")"
  [ -n "$signal_recovery_lease" ] &&
    [ "$signal_recovery_epoch" = "$signal_mapping_epoch" ] &&
    [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-next-delay-$client_proof")" = 15 ] && break
  [ -n "$signal_mapping_epoch" ] && [ "$signal_registered_epoch" = "$signal_mapping_epoch" ] && break
  sleep 0.05
done
if [ -n "$signal_recovery_lease" ] && [ "$signal_recovery_epoch" = "$signal_mapping_epoch" ]; then
  signal_recovery_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
  TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
    "$recovery_script" tick "$client_proof" "$signal_recovery_lease" "$signal_recovery_epoch"
  wait_for_lifecycle_count tool_context.tmux.register "$signal_recovery_registers"
elif [ -z "$signal_mapping_epoch" ] || [ "$signal_registered_epoch" != "$signal_mapping_epoch" ]; then
  printf 'signaled sync recovery handoff did not stabilize on current epoch: active=%s lease=%s recovery_epoch=%s mapping_epoch=%s delay=%s state=%s\n' \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" \
    "$signal_recovery_lease" "$signal_recovery_epoch" "$signal_mapping_epoch" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-next-delay-$client_proof")" \
    "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-state-$client_proof")" >&2
  exit 1
fi
post_signal_updates=$(( $(lifecycle_count tool_context.tmux.update) + 1 ))
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$sync_script" update "$client_proof" "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
wait_for_lifecycle_count tool_context.tmux.update "$post_signal_updates"

detach_race_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
detach_race_lease="detach-race-lease"
detach_queue_bin="$tmp_dir/detach-queue-bin"
detach_queue_log="$tmp_dir/detach-queue.log"
mkdir -p "$detach_queue_bin"
cat >"$detach_queue_bin/tmux" <<'DETACH_QUEUE_TMUX'
#!/bin/sh
if [ "$1" = run-shell ]; then
  printf '%s\n' "${3:-}" >>"$SMOKE_DETACH_QUEUE_LOG"
  exit 0
fi
exec "$SMOKE_REAL_TMUX" "$@"
DETACH_QUEUE_TMUX
chmod +x "$detach_queue_bin/tmux"
real_tmux="$(command -v tmux)"
smoke_tmux set-option -gq "@ibudo-tmux-recovery-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-recovery-lease-$client_proof" "$detach_race_lease"
smoke_tmux set-option -gq "@ibudo-tmux-recovery-epoch-$client_proof" "$detach_race_epoch"
smoke_tmux wait-for -L ibudo-tmux-runtime
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" tick "$client_proof" "$detach_race_lease" "$detach_race_epoch" >/dev/null 2>&1 &
detach_recovery_pid=$!
detach_runtime_waiter=""
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && [ -z "$detach_runtime_waiter" ]; do
  for sync_candidate in $(pgrep -P "$detach_recovery_pid" 2>/dev/null || true); do
    for child_pid in $(pgrep -P "$sync_candidate" 2>/dev/null || true); do
      case "$(ps -p "$child_pid" -o command= 2>/dev/null || true)" in
        *"tmux wait-for -L ibudo-tmux-runtime"*) detach_runtime_waiter="$child_pid" ;;
      esac
    done
  done
  [ -n "$detach_runtime_waiter" ] || sleep 0.01
done
[ -n "$detach_runtime_waiter" ] || {
  smoke_tmux wait-for -U ibudo-tmux-runtime
  kill -KILL "$detach_recovery_pid" 2>/dev/null || true
  wait "$detach_recovery_pid" 2>/dev/null || true
  printf 'recovery did not hold the mapping lock before successor publication\n' >&2
  exit 1
}
PATH="$detach_queue_bin:$PATH" SMOKE_REAL_TMUX="$real_tmux" SMOKE_DETACH_QUEUE_LOG="$detach_queue_log" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$unregister_script" queue "$client_proof" >/dev/null 2>&1 &
detach_queue_pid=$!
sleep 0.2
kill -0 "$detach_queue_pid" 2>/dev/null && [ ! -s "$detach_queue_log" ] || {
  smoke_tmux wait-for -U ibudo-tmux-runtime
  kill -KILL "$detach_recovery_pid" "$detach_queue_pid" 2>/dev/null || true
  wait "$detach_recovery_pid" 2>/dev/null || true
  wait "$detach_queue_pid" 2>/dev/null || true
  printf 'queued detach did not wait behind recovery publication\n' >&2
  exit 1
}
smoke_tmux wait-for -U ibudo-tmux-runtime
wait "$detach_recovery_pid"
wait "$detach_queue_pid"
detach_successor_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
detach_queued_command="$(sed -n '1p' "$detach_queue_log")"
[ -n "$detach_successor_epoch" ] && [ "$detach_successor_epoch" != "$detach_race_epoch" ] &&
  case "$detach_queued_command" in
    *" $client_proof $detach_successor_epoch") true ;;
    *) false ;;
  esac || {
  printf 'queued detach did not capture the recovery successor epoch: old=%s successor=%s command=%s\n' \
    "$detach_race_epoch" "$detach_successor_epoch" "$detach_queued_command" >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" sh -c "$detach_queued_command"
assert_client_mapping_absent "$client_proof"
[ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")" ] &&
  [ -z "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-epoch-$client_proof")" ] || {
  printf 'successor detach retained heartbeat ownership\n' >&2
  exit 1
}
seed_client_mapping "$client_proof" pane-plugin "$tmux_client_name" "$tmux_client_tty" "$tmux_session" "$tmux_window" "$tmux_pane" "$tmux_pane_tty"
reattached_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
[ "$reattached_epoch" != "$detach_successor_epoch" ] || {
  printf 'reattachment did not publish a distinct epoch\n' >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" on
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-lease-$client_proof" reattached-heartbeat
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-epoch-$client_proof" "$reattached_epoch"
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" sh -c "$detach_queued_command"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")" = "$reattached_epoch" ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-lease-$client_proof")" = reattached-heartbeat ] || {
  printf 'stale queued detach cleared a genuine later reattachment\n' >&2
  exit 1
}
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true

smoke_tmux set-hook -g 'client-active[7799]' 'run-shell -b true'
cleanup_recovery_lock_ready="$tmp_dir/cleanup-recovery-lock.ready"
cleanup_recovery_lock_hold="$tmp_dir/cleanup-recovery-lock.hold"
cleanup_recovery_scheduler_bin="$tmp_dir/cleanup-recovery-scheduler-bin"
cleanup_recovery_scheduler_log="$tmp_dir/cleanup-recovery-scheduler.log"
cleanup_recovery_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
mkdir -p "$cleanup_recovery_scheduler_bin"
: >"$cleanup_recovery_lock_hold"
: >"$cleanup_recovery_scheduler_log"
cat >"$cleanup_recovery_scheduler_bin/tmux" <<'CLEANUP_RECOVERY_TMUX'
#!/bin/sh
if [ "${1:-}" = run-shell ]; then
  printf '%s\n' "$*" >>"$SMOKE_CLEANUP_RECOVERY_SCHEDULER_LOG"
fi
exec "$SMOKE_REAL_TMUX" "$@"
CLEANUP_RECOVERY_TMUX
chmod +x "$cleanup_recovery_scheduler_bin/tmux"
IBUDO_TMUX_LOCK_READY_FILE="$cleanup_recovery_lock_ready" \
IBUDO_TMUX_LOCK_HOLD_FILE="$cleanup_recovery_lock_hold" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$cleanup_recovery_epoch" >/dev/null 2>&1 &
cleanup_recovery_holder_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -s "$cleanup_recovery_lock_ready" ]; do sleep 0.01; done
[ "$(cat "$cleanup_recovery_lock_ready" 2>/dev/null || true)" = "ibudo-tmux-recovery-$client_proof" ] || {
  rm -f "$cleanup_recovery_lock_hold"
  wait "$cleanup_recovery_holder_pid" 2>/dev/null || true
  printf 'cleanup race holder did not acquire the recovery lock\n' >&2
  exit 1
}
PATH="$cleanup_recovery_scheduler_bin:$PATH" \
SMOKE_REAL_TMUX="$real_tmux" \
SMOKE_CLEANUP_RECOVERY_SCHEDULER_LOG="$cleanup_recovery_scheduler_log" \
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" schedule "$client_proof" "$cleanup_recovery_epoch" >/dev/null 2>&1 &
cleanup_recovery_scheduler_pid=$!
cleanup_recovery_waiter=""
deadline=$((SECONDS + 3))
while [ "$SECONDS" -le "$deadline" ] && [ -z "$cleanup_recovery_waiter" ]; do
  for child_pid in $(pgrep -P "$cleanup_recovery_scheduler_pid" 2>/dev/null || true); do
    case "$(ps -p "$child_pid" -o command= 2>/dev/null || true)" in
      *"tmux wait-for -L ibudo-tmux-recovery-$client_proof"*) cleanup_recovery_waiter="$child_pid" ;;
    esac
  done
  [ -n "$cleanup_recovery_waiter" ] || sleep 0.01
done
[ -n "$cleanup_recovery_waiter" ] || {
  rm -f "$cleanup_recovery_lock_hold"
  kill -KILL "$cleanup_recovery_scheduler_pid" 2>/dev/null || true
  wait "$cleanup_recovery_holder_pid" 2>/dev/null || true
  wait "$cleanup_recovery_scheduler_pid" 2>/dev/null || true
  printf 'cleanup race scheduler did not queue behind the recovery lock\n' >&2
  exit 1
}
cleanup_runtime_ready="$tmp_dir/cleanup-runtime.ready"
cleanup_runtime_hold="$tmp_dir/cleanup-runtime.hold"
: >"$cleanup_runtime_hold"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_TMUX_RUNTIME_LOCK_READY_FILE="$cleanup_runtime_ready" \
IBUDO_TMUX_RUNTIME_LOCK_HOLD_FILE="$cleanup_runtime_hold" \
  "$plugin" unload >/dev/null 2>&1 &
cleanup_runtime_pid=$!
deadline=$((SECONDS + 2))
while [ "$SECONDS" -le "$deadline" ] && [ ! -e "$cleanup_runtime_ready" ]; do sleep 0.01; done
[ -e "$cleanup_runtime_ready" ] || {
  rm -f "$cleanup_recovery_lock_hold"
  kill -KILL "$cleanup_runtime_pid" 2>/dev/null || true
  kill -KILL "$cleanup_recovery_scheduler_pid" 2>/dev/null || true
  wait "$cleanup_recovery_holder_pid" 2>/dev/null || true
  wait "$cleanup_recovery_scheduler_pid" 2>/dev/null || true
  wait "$cleanup_runtime_pid" 2>/dev/null || true
  printf 'runtime cleanup did not acquire its serialization lock\n' >&2
  exit 1
}
[ "$(smoke_tmux show-options -gqv @ibudo-tmux-runtime-state)" = inactive ] || {
  rm -f "$cleanup_runtime_hold" "$cleanup_recovery_lock_hold"
  wait "$cleanup_recovery_holder_pid" 2>/dev/null || true
  wait "$cleanup_recovery_scheduler_pid" 2>/dev/null || true
  wait "$cleanup_runtime_pid" 2>/dev/null || true
  printf 'runtime cleanup did not deactivate before recovery cancellation\n' >&2
  exit 1
}
cleanup_race_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
  "$sync_script" update "$client_proof" "$cleanup_race_epoch" >/dev/null 2>&1 &
cleanup_race_sync_pid=$!
sleep 0.1
kill -0 "$cleanup_race_sync_pid" 2>/dev/null || {
  rm -f "$cleanup_runtime_hold" "$cleanup_recovery_lock_hold"
  wait "$cleanup_recovery_holder_pid" 2>/dev/null || true
  wait "$cleanup_recovery_scheduler_pid" 2>/dev/null || true
  wait "$cleanup_runtime_pid" 2>/dev/null || true
  wait "$cleanup_race_sync_pid" 2>/dev/null || true
  printf 'sync did not wait behind runtime cleanup\n' >&2
  exit 1
}
rm -f "$cleanup_runtime_hold"
sleep 0.1
rm -f "$cleanup_recovery_lock_hold"
wait "$cleanup_recovery_holder_pid"
wait "$cleanup_recovery_scheduler_pid"
wait "$cleanup_runtime_pid"
wait "$cleanup_race_sync_pid"
[ ! -s "$cleanup_recovery_scheduler_log" ] || {
  printf 'queued recovery scheduler started a job after runtime cleanup:\n%s\n' \
    "$(cat "$cleanup_recovery_scheduler_log")" >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" \
TMUX_PANE="$tmux_pane" \
IBUDO_SOCKET_PATH="$socket_path" \
IBUDO_APP_BOOT_ID=boot-plugin \
IBUDO_WORKSPACE_ID=workspace-plugin \
IBUDO_WORKSPACE_TAB_ID=tab-plugin \
IBUDO_PANE_ID=pane-plugin \
IBUDO_TMUX_CURRENT_IDENTITY=1 \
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
[ "$(smoke_tmux show-options -gqv @ibudo-tmux-diagnostic)" = unloaded ] || {
  printf 'explicit unload did not complete\n' >&2
  exit 1
}
assert_no_ibudo_hook global client-attached
[ -n "$(smoke_tmux show-hooks -g client-active | grep -F 'client-active[7799]' || true)" ] || {
  printf 'explicit unload removed a user-owned hook entry\n' >&2
  exit 1
}
[ -z "$(smoke_tmux show-options -gqv @ibudo-tmux-clients)" ] || {
  printf 'explicit unload retained client mappings\n' >&2
  exit 1
}
if smoke_tmux show-options -g 2>/dev/null |
  awk '$1 ~ /^@ibudo-tmux-(client-|pane-|heartbeat-(active|failures|lease|epoch)-|recovery-(active|lease|epoch|state|next-delay)-)/ { found = 1 } END { exit(found ? 0 : 1) }'; then
  printf 'sync republished runtime state after unload cleanup\n' >&2
  exit 1
fi

run_plugin_load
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
cleanup_reenabled_epoch="$(smoke_tmux show-options -gqv "@ibudo-tmux-client-$client_proof-epoch")"
smoke_tmux set-option -gq "@ibudo-tmux-heartbeat-active-$client_proof" off
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-lease-$client_proof" 2>/dev/null || true
smoke_tmux set-option -gu "@ibudo-tmux-heartbeat-epoch-$client_proof" 2>/dev/null || true
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" schedule "$client_proof" "$cleanup_reenabled_epoch"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-active-$client_proof")" = on ] &&
  [ "$(smoke_tmux show-options -gqv "@ibudo-tmux-recovery-epoch-$client_proof")" = "$cleanup_reenabled_epoch" ] || {
  printf 're-enabled runtime could not schedule recovery after cleanup race\n' >&2
  exit 1
}
TMUX="$tmux_socket_path,$tmux_pid,0" TMUX_PANE="$tmux_pane" \
  "$recovery_script" cancel "$client_proof" "$cleanup_reenabled_epoch"

smoke_tmux kill-server
deadline=$((SECONDS + 3))
while [ "$SECONDS" -le "$deadline" ] && kill -0 "$tmux_pid" 2>/dev/null; do sleep 0.01; done
if kill -0 "$tmux_pid" 2>/dev/null; then
  printf 're-enabled tmux server did not finish shutting down\n' >&2
  exit 1
fi
rm -f "$tmux_socket_path"

smoke_tmux new-session -d -s reenable 'sleep 300'
(
  ruby -rpty -e '
    env = {
      "TERM" => "xterm-256color",
      "IBUDO_SOCKET_PATH" => ARGV.fetch(1),
      "IBUDO_APP_BOOT_ID" => "boot-plugin",
      "IBUDO_WORKSPACE_ID" => "workspace-plugin",
      "IBUDO_WORKSPACE_TAB_ID" => "tab-disabled-detach",
      "IBUDO_PANE_ID" => "pane-disabled-detach"
    }
    PTY.spawn(env, "tmux", "-f", "/dev/null", "-L", ARGV.fetch(0), "attach-session", "-t", "reenable") do |reader, _writer, pid|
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
tmux_client_pid_disabled_detach=$!
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && [ -z "$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | sed -n '1p')" ]; do
  sleep 0.1
done
disabled_detach_client_name="$(smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | sed -n '1p')"
[ -n "$disabled_detach_client_name" ] || {
  printf 'expected re-enable regression client to attach\n' >&2
  exit 1
}
tmux_socket_path="$(smoke_tmux display-message -p '#{socket_path}')"
tmux_pid="$(smoke_tmux display-message -p '#{pid}')"
disabled_detach_client_tty="$(smoke_tmux list-clients -F '#{client_name} #{client_tty}' | awk -v client="$disabled_detach_client_name" '$1 == client { print $2; exit }')"
disabled_detach_tmux_pane="$(smoke_tmux list-panes -t reenable -F '#{pane_id}' | sed -n '1p')"
disabled_detach_client_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|client:$disabled_detach_client_name" | shasum -a 256 | awk '{ print $1 }')"
disabled_detach_tty_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|tty:$disabled_detach_client_tty" | shasum -a 256 | awk '{ print $1 }')"
disabled_detach_pane_proof="$(printf '%s' "$tmux_socket_path|$tmux_pid|pane:$disabled_detach_tmux_pane" | shasum -a 256 | awk '{ print $1 }')"
smoke_tmux set-option -gq @ibudo-tmux-heartbeat-seconds 1
disabled_detach_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
run_plugin_load
wait_for_lifecycle_count tool_context.tmux.register "$disabled_detach_expected_registers"
assert_client_mapping "$disabled_detach_client_proof" "pane-disabled-detach" "$disabled_detach_tmux_pane"

smoke_tmux set-option -gq @ibudo-tmux-enabled off
run_disabled_plugin_reload
assert_client_mapping "$disabled_detach_client_proof" "pane-disabled-detach" "$disabled_detach_tmux_pane"
smoke_tmux set-option -gq @ibudo-tmux-enabled on
disabled_detach_expected_registers=$(( $(lifecycle_count tool_context.tmux.register) + 1 ))
run_plugin_load
wait_for_lifecycle_count tool_context.tmux.register "$disabled_detach_expected_registers"
assert_client_mapping "$disabled_detach_client_proof" "pane-disabled-detach" "$disabled_detach_tmux_pane"
[ "$(smoke_tmux show-options -gqv "@ibudo-tmux-heartbeat-active-$disabled_detach_client_proof")" = on ] || {
  printf 'attached retained client did not resume heartbeat after re-enable\n' >&2
  exit 1
}

smoke_tmux set-option -gq @ibudo-tmux-enabled off
run_disabled_plugin_reload
assert_client_mapping "$disabled_detach_client_proof" "pane-disabled-detach" "$disabled_detach_tmux_pane"
smoke_tmux detach-client -t "$disabled_detach_client_name" 2>/dev/null || true
kill "$tmux_client_pid_disabled_detach" 2>/dev/null || true
wait "$tmux_client_pid_disabled_detach" 2>/dev/null || true
tmux_client_pid_disabled_detach=""
deadline=$((SECONDS + 5))
while [ "$SECONDS" -le "$deadline" ] && smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$disabled_detach_client_name" >/dev/null; do
  sleep 0.1
done
smoke_tmux list-clients -F '#{client_name}' 2>/dev/null | grep -Fx "$disabled_detach_client_name" >/dev/null && {
  printf 'disabled-detach client stayed attached\n' >&2
  exit 1
}
disabled_detach_before_reenable="$(request_count)"
disabled_detach_expected_unregisters=$(( $(lifecycle_count tool_context.tmux.unregister) + 1 ))
smoke_tmux set-option -gq @ibudo-tmux-enabled on
run_plugin_load
wait_for_lifecycle_count tool_context.tmux.unregister "$disabled_detach_expected_unregisters"
assert_client_mapping_absent "$disabled_detach_client_proof"
assert_client_mapping_absent "$disabled_detach_tty_proof"
assert_client_mapping_absent "$disabled_detach_pane_proof"
assert_client_list_count "$disabled_detach_client_proof" 0
sleep 2
ruby -rjson -e '
  before = ARGV.fetch(1).to_i
  pane = "pane:#{ARGV.fetch(2)}"
  forbidden = %w[tool_context.tmux.register tool_context.tmux.heartbeat]
  requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }.drop(before)
  leaked = requests.select { |request| forbidden.include?(request.dig("intent", "kind")) && request.dig("address", "pane") == pane }
  abort("detached retained client resumed lifecycle: #{leaked.map { |request| request.dig("intent", "kind") }.join(",")}") unless leaked.empty?
' "$capture_path" "$disabled_detach_before_reenable" "pane-disabled-detach"
smoke_tmux kill-server
deadline=$((SECONDS + 3))
while [ "$SECONDS" -le "$deadline" ] && kill -0 "$tmux_pid" 2>/dev/null; do sleep 0.01; done
if kill -0 "$tmux_pid" 2>/dev/null; then
  printf 're-enable regression tmux server did not finish shutting down\n' >&2
  exit 1
fi
rm -f "$tmux_socket_path"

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
  fake_loaded_proof="$(printf '%s' "$missing_format-loaded" | shasum -a 256 | awk '{ print $1 }')"
  for option_value in \
    "@ibudo-tmux-clients=$fake_loaded_proof" \
    "@ibudo-tmux-client-$fake_loaded_proof-socket=$socket_path" \
    "@ibudo-tmux-heartbeat-lease-$fake_loaded_proof=loaded-lease" \
    "@ibudo-tmux-recovery-active-$fake_loaded_proof=on"; do
    option="${option_value%%=*}"
    value="${option_value#*=}"
    IBUDO_FAKE_TMUX_LOG="$fake_log" IBUDO_FAKE_TMUX_STORE="$fake_store" \
      PATH="$fake_bin:$PATH" tmux set-option -gq "$option" "$value"
  done
  IBUDO_FAKE_TMUX_LOG="$fake_log" \
  IBUDO_FAKE_TMUX_STORE="$fake_store" \
  IBUDO_FAKE_TMUX_MISSING_FORMAT="$missing_format" \
  PATH="$fake_bin:$PATH" \
  "$plugin"
  grep -F "diagnostic=unsupported-tmux-surface" "$fake_log" >/dev/null || {
    printf 'unsupported tmux surface missing %s did not record diagnostic\n' "$missing_format" >&2
    exit 1
  }
  if awk -F '	' '$1 ~ /^@ibudo-tmux-(client-|heartbeat-(active|failures|lease)-|recovery-(active|lease|epoch|state|next-delay)-)/ || $1 == "@ibudo-tmux-clients" { found = 1 } END { exit(found ? 0 : 1) }' "$fake_store"; then
    printf 'unsupported transition retained loaded runtime state for %s\n' "$missing_format" >&2
    exit 1
  fi
  if grep -F "set-hook" "$fake_log" >/dev/null; then
    printf 'unsupported tmux surface missing %s attempted hook installation\n' "$missing_format" >&2
    exit 1
  fi
  if grep -F "$recovery_script" "$fake_log" >/dev/null; then
    printf 'unsupported tmux surface missing %s attempted recovery\n' "$missing_format" >&2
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

run_unsupported_format_case session_id
run_unsupported_format_case client_tty
run_unsupported_format_case hook_client

if smoke_tmux info >/dev/null 2>&1; then
  printf 'disposable tmux server remained after smoke cleanup point\n' >&2
  exit 1
fi

printf '%s\n' "ibudo-tmux smoke passed"
