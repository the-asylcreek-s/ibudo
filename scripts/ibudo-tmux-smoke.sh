#!/bin/sh

set -eu

repo_root="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
helper="$repo_root/Ibudo/tool-integrations/ibudo-tmux/ibudo-tmux"
tmp_dir="${TMPDIR:-/tmp}/ibudo-tmux-smoke-$$"
socket_path="$tmp_dir/control.sock"
capture_path="$tmp_dir/requests.jsonl"

cleanup() {
  if [ "${server_pid:-}" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  rm -rf "$tmp_dir"
}

trap cleanup EXIT
mkdir -p "$tmp_dir"

ruby -rsocket -rjson -rtimeout -e '
  socket_path = ARGV.fetch(0)
  capture_path = ARGV.fetch(1)
  File.unlink(socket_path) if File.exist?(socket_path)
  server = UNIXServer.new(socket_path)
  File.write(capture_path, "")
  begin
    loop do
      client = Timeout.timeout(5) { server.accept }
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

while [ ! -S "$socket_path" ]; do
  sleep 0.01
done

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

wait "$server_pid"
server_pid=""

ruby -rjson -e '
  requests = File.readlines(ARGV.fetch(0), chomp: true).map { |line| JSON.parse(line) }
  lifecycle = requests.reject { |request| request.dig("intent", "kind") == "context.current" }
  abort("expected 5 lifecycle requests") unless lifecycle.length == 5
  register = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.register" }
  update = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.update" }
  heartbeat = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.heartbeat" }
  unregister = lifecycle.find { |request| request.dig("intent", "kind") == "tool_context.tmux.unregister" }
  instance_ids = lifecycle.map { |request| request.dig("source", "instance_id") }
  abort("expected bounded instance ids") unless instance_ids.all? { |instance_id| instance_id && instance_id.length <= 128 }
  abort("expected changed update instance id") unless update.dig("source", "instance_id") != register.dig("source", "instance_id")
  abort("expected stale heartbeat instance id") unless heartbeat.dig("source", "instance_id") == register.dig("source", "instance_id")
  abort("expected stale unregister instance id") unless unregister.dig("source", "instance_id") == register.dig("source", "instance_id")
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

printf '%s\n' "ibudo-tmux smoke passed"
