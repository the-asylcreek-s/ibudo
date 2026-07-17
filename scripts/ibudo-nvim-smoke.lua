local uv = vim.uv or vim.loop

local plugin_root = vim.env.IBUDO_NVIM_PLUGIN_ROOT
  or vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
    .. "/Ibudo/tool-integrations/ibudo.nvim"
package.path = plugin_root .. "/lua/?.lua;" .. plugin_root .. "/lua/?/init.lua;" .. package.path

local function encode(value)
  return vim.json.encode(value)
end

local function decode(value)
  return vim.json.decode(value)
end

local function assert_true(value, message)
  if not value then
    error(message, 2)
  end
end

local function assert_equal(actual, expected, message)
  if actual ~= expected then
    error(string.format("%s\nexpected: %s\nactual: %s", message, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function realpath(path)
  return uv.fs_realpath(path) or vim.fs.normalize(path)
end

local function start_server(handler)
  local path = vim.fn.tempname() .. ".sock"
  local server = uv.new_pipe(false)
  assert_true(server:bind(path), "failed to bind fake Ibudo socket")
  local requests = {}

  server:listen(32, function()
    local client = uv.new_pipe(false)
    server:accept(client)
    local chunks = {}
    client:read_start(function(read_error, data)
      assert_true(not read_error, "fake socket read failed")
      if data then
        chunks[#chunks + 1] = data
        return
      end

      local raw = table.concat(chunks)
      local request = decode(raw)
      requests[#requests + 1] = { raw = raw, request = request }
      local response = handler(request)
      if type(response) == "function" then
        response(client)
      else
        client:write(encode(response))
        client:shutdown(function()
          if not client:is_closing() then
            client:close()
          end
        end)
      end
    end)
  end)

  return {
    path = path,
    requests = requests,
    close = function()
      if not server:is_closing() then
        server:close()
      end
      pcall(uv.fs_unlink, path)
    end,
  }
end

local function plugin_rpc_roundtrip(path, payload, timeout)
  local client = uv.new_pipe(false)
  local chunks = {}
  local response
  local failure
  local done = false

  client:connect(path, function(connect_error)
    if connect_error then
      failure = "failed to connect to plugin RPC socket"
      done = true
      return
    end
    client:read_start(function(read_error, data)
      if read_error then
        failure = "plugin RPC read failed"
        done = true
        return
      end
      if data then
        chunks[#chunks + 1] = data
        return
      end

      local ok, decoded = pcall(decode, table.concat(chunks))
      if ok then
        response = decoded
      else
        failure = "plugin RPC response was invalid"
      end
      done = true
      if client and not client:is_closing() then
        client:close()
      end
    end)
    client:write(encode(payload))
    client:shutdown()
  end)

  assert_true(vim.wait(timeout or 1000, function()
    return done
  end, 10), "timed out waiting for plugin RPC response")
  assert_true(not failure, failure)
  return response
end

local function lifecycle_handler(request)
  if request.intent.kind == "context.current" then
    return { ok = true, data = { context_generation = 1 } }
  end
  return { ok = true, data = { context_generation = 1 } }
end

local function delayed_update_lifecycle_handler(delay)
  return function(request)
    if request.intent.kind ~= "tool_context.nvim.update" then
      return lifecycle_handler(request)
    end
    return function(client)
      local timer = uv.new_timer()
      timer:start(delay, 0, function()
        timer:stop()
        timer:close()
        client:write(encode({ ok = true, data = { context_generation = 1 } }))
        client:shutdown(function()
          if not client:is_closing() then
            client:close()
          end
        end)
      end)
    end
  end
end

local function stalled_update_lifecycle_handler()
  local stalled_clients = {}
  return function(request)
    if request.intent.kind ~= "tool_context.nvim.update" then
      return lifecycle_handler(request)
    end
    return function(client)
      stalled_clients[#stalled_clients + 1] = client
    end
  end
end

local function rejected_update_lifecycle_handler(request)
  if request.intent.kind == "tool_context.nvim.update" then
    return {
      ok = false,
      error = {
        code = "stale_request",
        diagnostic_code = "nvim_instance_stale",
      },
    }
  end
  return lifecycle_handler(request)
end

local function setup_ibudo(socket_path)
  vim.env.IBUDO_SOCKET_PATH = socket_path
  vim.env.IBUDO_APP_BOOT_ID = "boot-1"
  vim.env.IBUDO_WORKSPACE_ID = "workspace-1"
  vim.env.IBUDO_WORKSPACE_TAB_ID = "tab-1"
  vim.env.IBUDO_PANE_ID = "pane-1"
  require("ibudo").setup()
end

local function wait_for(requests, predicate, timeout)
  local found
  vim.wait(timeout or 1000, function()
    for _, entry in ipairs(requests) do
      if predicate(entry) then
        found = entry
        return true
      end
    end
    return false
  end, 10)
  return found
end

local function count_requests(requests, kind)
  local count = 0
  for _, entry in ipairs(requests) do
    if entry.request.intent.kind == kind then
      count = count + 1
    end
  end
  return count
end

local function wait_for_request_count(requests, kind, minimum, timeout)
  return vim.wait(timeout or 1000, function()
    return count_requests(requests, kind) >= minimum
  end, 10)
end

local function normal_windows()
  local windows = {}
  for _, window in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(window).relative == "" then
      local position = vim.api.nvim_win_get_position(window)
      local height = vim.api.nvim_win_get_height(window)
      local width = vim.api.nvim_win_get_width(window)
      windows[#windows + 1] = {
        id = window,
        row = position[1],
        col = position[2],
        bottom = position[1] + height,
        right = position[2] + width,
        center_row = position[1] + height / 2,
        center_col = position[2] + width / 2,
      }
    end
  end
  return windows
end

local function edge_window(horizontal, vertical)
  local windows = normal_windows()
  local target
  for _, window in ipairs(windows) do
    if not target then
      target = window
    elseif horizontal == "left" and window.col < target.col then
      target = window
    elseif horizontal == "right" and window.col > target.col then
      target = window
    elseif window.col == target.col then
      if vertical == "top" and window.row < target.row then
        target = window
      elseif vertical == "bottom" and window.row > target.row then
        target = window
      end
    end
  end
  return target and target.id
end

local function nearest_left_edge_window(current_window)
  local windows = normal_windows()
  local current
  for _, window in ipairs(windows) do
    if window.id == current_window then
      current = window
      break
    end
  end
  assert_true(current, "current window must be in normal window list")
  local target
  for _, window in ipairs(windows) do
    if window.id ~= current_window and window.col < current.col then
      local distance = math.abs(window.center_row - current.center_row)
      if
        not target
        or window.col < target.col
        or (window.col == target.col and distance < target.distance)
        or (window.col == target.col and distance == target.distance and window.id < target.id)
      then
        target = {
          id = window.id,
          col = window.col,
          row = window.row,
          distance = distance,
        }
      end
    end
  end
  return target
end

local function run_empty_payload_test()
  local server = start_server(lifecycle_handler)
  setup_ibudo(server.path)

  assert_true(wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.heartbeat"
  end, 6200), "missing heartbeat request")

  require("ibudo").unload()

  assert_true(wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.unregister"
  end), "missing unregister request")

  local heartbeat = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.heartbeat"
  end)
  local unregister = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.unregister"
  end)

  assert_true(heartbeat.raw:find('"payload":{}', 1, true), "heartbeat payload must encode as JSON object")
  assert_true(unregister.raw:find('"payload":{}', 1, true), "unregister payload must encode as JSON object")

  server.close()
end

local function run_rejected_action_test()
  local source = vim.fn.tempname()
  local target = vim.fn.tempname()
  vim.fn.writefile({ "source" }, source)
  vim.fn.writefile({ "target" }, target)
  vim.cmd.edit(vim.fn.fnameescape(source))

  local server = start_server(function(request)
    if request.intent.kind == "context.current" then
      return { ok = true, data = { context_generation = 1 } }
    end
    if request.intent.kind == "action.run" then
      return {
        ok = false,
        error = {
          code = "stale_request",
          diagnostic_code = "nvim_instance_stale",
        },
      }
    end
    return { ok = true, data = { context_generation = 1 } }
  end)

  setup_ibudo(server.path)
  assert_true(wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end), "missing register request")

  local ok = pcall(vim.cmd.IbudoOpenPath, target)
  assert_true(ok, "IbudoOpenPath should report rejection without aborting")

  assert_true(wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "action.run"
  end), "missing open action request")

  assert_true(vim.wait(1000, function()
    return realpath(vim.api.nvim_buf_get_name(0)) == realpath(target)
  end, 10), "rejected Ibudo action should use native edit fallback")

  require("ibudo").unload()
  server.close()
  pcall(uv.fs_unlink, source)
  pcall(uv.fs_unlink, target)
end

local function run_no_socket_outside_tmux_fallback_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local source = vim.fn.tempname()
  local target = vim.fn.tempname()
  vim.fn.writefile({ "source" }, source)
  vim.fn.writefile({ "target" }, target)
  vim.cmd.edit(vim.fn.fnameescape(source))

  vim.env.TMUX = nil
  vim.env.TMUX_PANE = nil
  setup_ibudo(nil)
  local ok = pcall(vim.cmd.IbudoOpenPath, target)
  assert_true(ok, "IbudoOpenPath should preserve native fallback without an endpoint outside tmux")

  assert_true(vim.wait(1000, function()
    return realpath(vim.api.nvim_buf_get_name(0)) == realpath(target)
  end, 10), "missing endpoint outside tmux should open native fallback")

  require("ibudo").unload()
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
  pcall(uv.fs_unlink, source)
  pcall(uv.fs_unlink, target)
end

local function run_rpc_open_file_fast_event_test()
  local target = vim.fn.tempname()
  vim.fn.writefile({ "target" }, target)

  local server = start_server(lifecycle_handler)
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.open_file",
    path = target,
    mode = "current_window",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  })

  assert_true(response.ok, "plugin RPC open-file request failed")
  assert_true(vim.wait(1000, function()
    return realpath(vim.api.nvim_buf_get_name(0)) == realpath(target)
  end, 10), "plugin RPC open-file request did not open target")

  require("ibudo").unload()
  server.close()
  pcall(uv.fs_unlink, target)
end

local function run_rpc_try_move_split_test()
  local server = start_server(delayed_update_lifecycle_handler(120))
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  vim.cmd.enew()
  vim.cmd.vsplit()
  vim.cmd.wincmd("h")
  local left = vim.api.nvim_get_current_win()
  local before_update_count = count_requests(server.requests, "tool_context.nvim.update")
  local started = uv.now()
  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.try_move",
    direction = "right",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  })

  assert_true(response.ok, "plugin RPC try-move request failed")
  assert_true(uv.now() - started >= 100, "handled try-move should wait for lifecycle update acceptance")
  assert_equal(response.result, "handled", "try-move should report handled after split focus changes")
  assert_equal(response.updated, true, "try-move should expose prompt lifecycle update success")
  assert_true(vim.api.nvim_get_current_win() ~= left, "try-move should focus another nvim window")
  assert_true(
    wait_for_request_count(server.requests, "tool_context.nvim.update", before_update_count + 1),
    "handled try-move should send lifecycle update before returning"
  )

  local edge = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.try_move",
    direction = "right",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  })

  assert_true(edge.ok, "plugin RPC try-move edge request failed")
  assert_equal(edge.result, "edge", "try-move should report edge when focus cannot move")

  require("ibudo").unload()
  server.close()
end

local function run_rpc_focus_edge_split_test()
  local server = start_server(delayed_update_lifecycle_handler(120))
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  vim.cmd.enew()
  vim.cmd.vsplit()
  vim.cmd.wincmd("h")
  local left = vim.api.nvim_get_current_win()
  vim.cmd.wincmd("l")
  assert_true(vim.api.nvim_get_current_win() ~= left, "test layout should start away from left edge")

  local before_update_count = count_requests(server.requests, "tool_context.nvim.update")
  local started = uv.now()
  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.focus_edge",
    direction = "left",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  })

  assert_true(response.ok, "plugin RPC focus-edge request failed")
  assert_true(uv.now() - started >= 100, "handled focus-edge should wait for lifecycle update acceptance")
  assert_equal(response.result, "handled", "focus-edge should report handled")
  assert_equal(response.updated, true, "focus-edge should expose prompt lifecycle update success")
  assert_equal(vim.api.nvim_get_current_win(), left, "focus-edge should select the incoming edge split")
  assert_true(
    wait_for_request_count(server.requests, "tool_context.nvim.update", before_update_count + 1),
    "handled focus-edge should send lifecycle update before returning"
  )

  require("ibudo").unload()
  server.close()
end

local function run_rpc_focus_edge_nearest_split_test()
  local server = start_server(lifecycle_handler)
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  vim.cmd.only()
  vim.cmd.enew()
  vim.cmd.vsplit()
  vim.cmd.split()
  vim.cmd.wincmd("h")
  vim.cmd.split()

  local lower_right = edge_window("right", "bottom")
  assert_true(lower_right, "test layout should have lower-right split")
  vim.api.nvim_set_current_win(lower_right)
  local lower_left = nearest_left_edge_window(lower_right)
  assert_true(lower_left and lower_left.id ~= lower_right, "test layout should have left-edge split near lower-right")

  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.focus_edge",
    direction = "left",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  })

  assert_true(response.ok, "plugin RPC focus-edge nearest request failed")
  assert_equal(response.result, "handled", "focus-edge nearest request should report handled")
  assert_equal(vim.api.nvim_get_current_win(), lower_left.id, "focus-edge should choose nearest perpendicular split")

  require("ibudo").unload()
  server.close()
end

local function run_rpc_try_move_update_failure_reports_handled_test()
  local server = start_server(rejected_update_lifecycle_handler)
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  vim.cmd.only()
  vim.cmd.enew()
  vim.cmd.vsplit()
  vim.cmd.wincmd("h")
  local left = vim.api.nvim_get_current_win()
  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.try_move",
    direction = "right",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  })

  assert_true(response.ok, "try-move with rejected update should still return success")
  assert_equal(response.result, "handled", "try-move should report handled after focus moved")
  assert_equal(response.updated, false, "try-move should expose rejected lifecycle update separately")
  assert_true(vim.api.nvim_get_current_win() ~= left, "try-move should keep the nvim focus movement")

  require("ibudo").unload()
  server.close()
end

local function run_rpc_try_move_stalled_update_reports_handled_test()
  local server = start_server(stalled_update_lifecycle_handler())
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  vim.cmd.only()
  vim.cmd.enew()
  vim.cmd.vsplit()
  vim.cmd.wincmd("h")
  local left = vim.api.nvim_get_current_win()
  local before_update_count = count_requests(server.requests, "tool_context.nvim.update")
  local started = uv.now()
  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.try_move",
    direction = "right",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  }, 1000)

  assert_true(response.ok, "try-move with stalled update should still return success")
  assert_equal(response.result, "handled", "try-move should report handled after focus moved")
  assert_equal(response.updated, false, "try-move should expose stalled lifecycle update separately")
  assert_true(uv.now() - started < 1000, "try-move should return before caller timeout when update stalls")
  assert_true(vim.api.nvim_get_current_win() ~= left, "try-move should keep the nvim focus movement")
  assert_true(
    wait_for_request_count(server.requests, "tool_context.nvim.update", before_update_count + 1),
    "handled try-move should still attempt lifecycle update"
  )

  require("ibudo").unload()
  server.close()
end

local function run_rpc_focus_edge_no_target_test()
  local server = start_server(lifecycle_handler)
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  vim.cmd.only()
  vim.cmd.enew()
  local current = vim.api.nvim_get_current_win()
  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, {
    kind = "tool.nvim.focus_edge",
    direction = "left",
    pane_id = "pane-1",
    instance_id = register.request.source.instance_id,
  })

  assert_true(response.ok, "plugin RPC focus-edge edge request failed")
  assert_equal(response.result, "edge", "focus-edge should report edge without another usable split")
  assert_equal(vim.api.nvim_get_current_win(), current, "focus-edge edge should not change current window")

  require("ibudo").unload()
  server.close()
end

local function run_rpc_malformed_payload_test()
  local server = start_server(lifecycle_handler)
  setup_ibudo(server.path)

  local register = wait_for(server.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(register, "missing register request")

  local response = plugin_rpc_roundtrip(register.request.intent.payload.rpc_address, "primitive")

  assert_true(not response.ok, "malformed primitive RPC payload should be rejected")
  assert_equal(response.code, "nvim_rpc_rejected", "malformed primitive RPC payload should return bounded rejection")

  require("ibudo").unload()
  server.close()
end

local function binding_json(socket_path, pane, overrides)
  overrides = overrides or {}
  return encode({
    schema_version = 1,
    binding_epoch = overrides.binding_epoch or string.rep("a", 64),
    ibudo = {
      socket_path = socket_path,
      app_boot_id = overrides.app_boot_id or "boot-2",
      workspace_id = overrides.workspace_id or "workspace-2",
      workspace_tab_id = overrides.workspace_tab_id or "tab-2",
      pane_id = overrides.pane_id or "pane-2",
    },
    tmux = {
      socket_path = "/private/tmp/tmux-test/default",
      server_pid = 43210,
      pane = pane or "%3",
      client_name = overrides.client_name or "client-1",
      client_tty = overrides.client_tty or "/dev/ttys700",
      pane_tty = overrides.pane_tty or "/dev/ttys777",
    },
    client_proof = overrides.client_proof or string.rep("b", 64),
    requested_pane = pane or "%3",
  })
end

local function run_startup_pane_identity_isolation_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local original_system = vim.system
  local inherited = start_server(lifecycle_handler)
  local endpoint = start_server(lifecycle_handler)
  local startup_proofs = {}
  local registrations = {}

  vim.env.TMUX = "/private/tmp/tmux-test/default,43210,0"

  for _, pane in ipairs({ "%3", "%7" }) do
    local active_pane = pane
    local expected_pane_tty = "/dev/ttys8" .. pane:gsub("%%", "")
    vim.env.TMUX_PANE = pane
    vim.system = function(argv, _, callback)
      local requested_pane = argv[1] == "tmux" and argv[7] or argv[4]
      local stdout = argv[1] == "tmux"
          and "43210|" .. requested_pane .. "|" .. expected_pane_tty .. "\n"
        or binding_json(endpoint.path, requested_pane, {
          pane_id = "pane-" .. requested_pane:gsub("%%", ""),
          client_name = "client-" .. requested_pane:gsub("%%", ""),
          client_tty = "/dev/ttys7" .. requested_pane:gsub("%%", ""),
          pane_tty = expected_pane_tty,
        })
      local timer = uv.new_timer()
      timer:start(30, 0, function()
        timer:stop()
        timer:close()
        callback({ code = 0, stdout = stdout, stderr = "" })
      end)
      return {
        kill = function()
          if not timer:is_closing() then
            timer:stop()
            timer:close()
          end
        end,
      }
    end

    setup_ibudo(inherited.path)
    active_pane = pane == "%3" and "%7" or "%3"
    local registration = wait_for(endpoint.requests, function(entry)
      return entry.request.intent.kind == "tool_context.nvim.register"
        and entry.request.source.instance_id ~= startup_proofs.instance_id
    end, 2000)
    assert_true(registration, "startup should register against its pane binding")
    local identity = registration.request.intent.payload.tmux_identity
    assert_equal(identity.tmux_pane, pane, "startup must retain its inherited TMUX_PANE")
    assert_equal(identity.client_name, "client-" .. pane:gsub("%%", ""), "startup must carry its client proof")
    assert_equal(identity.client_tty, "/dev/ttys7" .. pane:gsub("%%", ""), "startup must carry its client tty proof")
    assert_equal(identity.pane_tty, expected_pane_tty, "startup must carry its pane-scoped proof")
    assert_equal(
      registration.request.address.pane,
      "pane:pane-" .. pane:gsub("%%", ""),
      "startup route and tmux proof must describe the same pane"
    )
    assert_true(identity.tmux_pane ~= active_pane, "active-pane switches must not retarget delayed startup")
    assert_true(vim.wait(1000, function()
      return vim.env.IBUDO_PANE_ID == "pane-" .. pane:gsub("%%", "")
    end, 10), "startup should commit only after registration acknowledgement")
    registrations[#registrations + 1] = registration
    startup_proofs.instance_id = registration.request.source.instance_id
    require("ibudo").unload()
  end

  assert_equal(#inherited.requests, 0, "inherited Ibudo route must remain only an untrusted candidate")
  assert_true(
    registrations[1].request.source.instance_id ~= registrations[2].request.source.instance_id,
    "each startup context must preserve its own Neovim instance identity"
  )
  assert_true(
    registrations[1].request.intent.payload.tmux_identity.tmux_pane
      ~= registrations[2].request.intent.payload.tmux_identity.tmux_pane,
    "startup contexts must not cross-associate pane proofs"
  )
  inherited.close()
  endpoint.close()
  vim.system = original_system
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
end

local function run_recovery_state_machine_test()
  local responses = {
    { 0, "" },
    { 0, "43210|%3|/dev/ttys777\n" },
    { 0, binding_json("/tmp/endpoint-b.sock") },
    { 0, "43210|%3|/dev/ttys777\n" },
    { 0, binding_json("/tmp/endpoint-b.sock") },
    { 0, "43210|%3|/dev/ttys777\n" },
  }
  local argv_calls = {}
  local scheduled = {}
  local active_processes = 0
  local maximum_active_processes = 0
  local handshake_count = 0
  local committed

  local function run(argv, callback)
    argv_calls[#argv_calls + 1] = vim.deepcopy(argv)
    local response = table.remove(responses, 1)
    assert_true(response, "unexpected recovery process invocation")
    active_processes = active_processes + 1
    maximum_active_processes = math.max(maximum_active_processes, active_processes)
    local cancelled = false
    vim.schedule(function()
      if cancelled then
        return
      end
      active_processes = active_processes - 1
      callback(response[1], response[2], "")
    end)
    return {
      cancel = function()
        if not cancelled then
          cancelled = true
          active_processes = active_processes - 1
        end
      end,
    }
  end

  local function defer(delay, callback)
    local entry = { delay = delay, callback = callback, cancelled = false }
    scheduled[#scheduled + 1] = entry
    return {
      cancel = function()
        entry.cancelled = true
      end,
    }
  end

  local controller = require("ibudo.recovery").new({
    tmux = "/private/tmp/tmux-test/default,43210,0",
    pane = "%3",
    helper_path = "/plugin/bin/ibudo-tmux",
    decode = decode,
    run = run,
    defer = defer,
    handshake = function(candidate, callback)
      handshake_count = handshake_count + 1
      vim.schedule(function()
        callback(handshake_count > 1, "transient")
      end)
      return { cancel = function() end }
    end,
    commit = function(candidate)
      committed = vim.deepcopy(candidate)
    end,
  })

  assert_true(controller:start("transport"), "recovery should start with a valid tmux seed")
  assert_true(not controller:start("startup"), "recovery must remain single-flight")
  assert_true(vim.wait(1000, function()
    return #scheduled == 1
  end, 10), "binding-not-ready should schedule one retry")
  assert_equal(scheduled[1].delay, 1000, "first recovery retry should remain bounded")
  scheduled[1].callback()
  assert_true(vim.wait(1000, function()
    return #scheduled == 2
  end, 10), "candidate rejection should stay in recovery")
  assert_equal(scheduled[2].delay, 2000, "second recovery retry should remain bounded")
  scheduled[2].callback()
  assert_true(vim.wait(1000, function()
    return committed ~= nil
  end, 10), "accepted candidate should commit")

  assert_true(not controller:is_running(), "accepted recovery should release its lease")
  assert_equal(maximum_active_processes, 1, "recovery must not overlap binding processes")
  assert_equal(handshake_count, 2, "recovery should not duplicate candidate registration")
  assert_equal(committed.socket_path, "/tmp/endpoint-b.sock", "recovery should commit current endpoint")
  assert_equal(committed.tmux_identity.tmux_pane, "%3", "recovery should keep inherited tmux pane identity")
  assert_equal(committed.tmux_identity.pane_tty, "/dev/ttys777", "recovery should keep validated pane proof")
  assert_true(
    vim.deep_equal(argv_calls[1], { "/plugin/bin/ibudo-tmux", "identity", "--pane", "%3" }),
    "binding query must use argv"
  )
  assert_equal(argv_calls[2][1], "tmux", "pane ownership probe must use argv")
  for _, argv in ipairs(argv_calls) do
    assert_true(type(argv) == "table", "recovery must never use a shell command string")
  end
end

local function run_recovery_rejection_and_cancellation_test()
  local wrong_server_binding = decode(binding_json("/tmp/endpoint-b.sock"))
  wrong_server_binding.tmux.server_pid = 98765
  local missing_proof_binding = decode(binding_json("/tmp/endpoint-b.sock"))
  missing_proof_binding.tmux.pane_tty = nil
  local invalid_bindings = {
    { name = "wrong-pane", value = binding_json("/tmp/endpoint-b.sock", "%7") },
    { name = "malformed", value = "{" },
    { name = "ambiguous", value = binding_json("/tmp/one.sock") .. binding_json("/tmp/two.sock") },
    {
      name = "wrong-server",
      value = encode(wrong_server_binding),
    },
    { name = "missing-proof", value = encode(missing_proof_binding) },
  }
  for _, invalid in ipairs(invalid_bindings) do
    local handshake_count = 0
    local stopped
    local controller = require("ibudo.recovery").new({
      tmux = "/private/tmp/tmux-test/default,43210,0",
      pane = "%3",
      helper_path = "/plugin/bin/ibudo-tmux",
      decode = decode,
      run = function(_, callback)
        vim.schedule(function()
          callback(0, invalid.value, "")
        end)
        return { cancel = function() end }
      end,
      defer = function(_, _)
        error("invalid binding must not schedule retry")
      end,
      handshake = function()
        handshake_count = handshake_count + 1
      end,
      commit = function()
        error("invalid binding must not commit")
      end,
      on_stop = function(reason)
        stopped = reason
      end,
    })
    controller:start("transport")
    assert_true(vim.wait(1000, function()
      return stopped ~= nil
    end, 10), invalid.name .. " binding should stop recovery")
    assert_equal(stopped, "invalid_binding", invalid.name .. " binding should fail closed")
    assert_equal(handshake_count, 0, invalid.name .. " binding must not reach registration")
  end

  local mismatched_probe_stopped
  local probe_invocation = 0
  local mismatched_probe = require("ibudo.recovery").new({
    tmux = "/private/tmp/tmux-test/default,43210,0",
    pane = "%3",
    helper_path = "/plugin/bin/ibudo-tmux",
    decode = decode,
    run = function(_, callback)
      probe_invocation = probe_invocation + 1
      local stdout = probe_invocation == 1 and binding_json("/tmp/endpoint-b.sock")
        or "43210|%3|/dev/ttys999\n"
      vim.schedule(function()
        callback(0, stdout, "")
      end)
      return { cancel = function() end }
    end,
    handshake = function()
      error("mismatched live pane proof must not reach registration")
    end,
    commit = function()
      error("mismatched live pane proof must not commit")
    end,
    on_stop = function(reason)
      mismatched_probe_stopped = reason
    end,
  })
  mismatched_probe:start("transport")
  assert_true(vim.wait(1000, function()
    return mismatched_probe_stopped ~= nil
  end, 10), "mismatched live pane proof should stop recovery")
  assert_equal(mismatched_probe_stopped, "invalid_ownership", "live pane proof mismatch should fail closed")

  local process_cancelled = false
  local hanging = require("ibudo.recovery").new({
    tmux = "/private/tmp/tmux-test/default,43210,0",
    pane = "%3",
    helper_path = "/plugin/bin/ibudo-tmux",
    decode = decode,
    run = function()
      return {
        cancel = function()
          process_cancelled = true
        end,
      }
    end,
    handshake = function() end,
    commit = function() end,
  })
  hanging:start("transport")
  hanging:stop("unload")
  assert_true(process_cancelled, "unload should cancel an in-flight binding query")
  assert_true(not hanging:is_running(), "unload should release recovery state")

  local timer_cancelled = false
  local timer_created = false
  local invocation = 0
  local waiting = require("ibudo.recovery").new({
    tmux = "/private/tmp/tmux-test/default,43210,0",
    pane = "%3",
    helper_path = "/plugin/bin/ibudo-tmux",
    decode = decode,
    run = function(_, callback)
      invocation = invocation + 1
      local stdout = invocation == 1 and "" or "43210|%3|/dev/ttys777\n"
      vim.schedule(function()
        callback(0, stdout, "")
      end)
      return { cancel = function() end }
    end,
    defer = function()
      timer_created = true
      return {
        cancel = function()
          timer_cancelled = true
        end,
      }
    end,
    handshake = function() end,
    commit = function() end,
  })
  waiting:start("transport")
  assert_true(vim.wait(1000, function()
    return invocation == 2 and timer_created
  end, 10), "binding-not-ready should verify the inherited pane")
  waiting:stop("unload")
  assert_true(timer_cancelled, "unload should cancel a pending recovery timer")

  local outside_tmux = require("ibudo.recovery").new({
    pane = nil,
    helper_path = "/plugin/bin/ibudo-tmux",
    decode = decode,
    handshake = function() end,
    commit = function() end,
  })
  assert_true(not outside_tmux:start("startup"), "Neovim outside tmux must not adopt a global endpoint")

  local untrusted_reason_runs = 0
  local untrusted_reason = require("ibudo.recovery").new({
    tmux = "/private/tmp/tmux-test/default,43210,0",
    pane = "%3",
    helper_path = "/plugin/bin/ibudo-tmux",
    decode = decode,
    run = function()
      untrusted_reason_runs = untrusted_reason_runs + 1
    end,
    handshake = function() end,
    commit = function() end,
  })
  assert_true(not untrusted_reason:start("/tmp/socket"), "untrusted recovery reasons must fail closed")
  assert_equal(untrusted_reason_runs, 0, "untrusted recovery reasons must not query or register")
end

local function run_same_process_rebind_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local original_system = vim.system
  local system_active = 0
  local maximum_system_active = 0
  local system_calls = {}
  local pending_registration_client
  local delayed_endpoint_a_clients = {}
  local endpoint_a_register_count = 0
  local binding_socket
  local binding_overrides

  vim.env.TMUX = "/private/tmp/tmux-test/default,43210,0"
  vim.env.TMUX_PANE = "%3"

  local endpoint_a = start_server(function(request)
    if request.intent.kind == "tool_context.nvim.update" then
      return function(client)
        delayed_endpoint_a_clients[#delayed_endpoint_a_clients + 1] = client
      end
    end
    if request.intent.kind == "tool_context.nvim.register" then
      endpoint_a_register_count = endpoint_a_register_count + 1
      if endpoint_a_register_count > 1 then
        return {
          ok = false,
          error = {
            code = "stale_request",
            diagnostic_code = "app_boot_id_mismatch",
          },
        }
      end
    end
    return lifecycle_handler(request)
  end)
  binding_socket = endpoint_a.path
  binding_overrides = {
    app_boot_id = "boot-1",
    workspace_id = "workspace-initial",
    workspace_tab_id = "tab-initial",
    pane_id = "pane-initial",
  }
  vim.system = function(argv, _, callback)
    system_calls[#system_calls + 1] = vim.deepcopy(argv)
    system_active = system_active + 1
    maximum_system_active = math.max(maximum_system_active, system_active)
    local cancelled = false
    local stdout = argv[1] == "tmux"
        and "43210|%3|/dev/ttys777\n"
      or binding_json(binding_socket, nil, binding_overrides)
    vim.schedule(function()
      if cancelled then
        return
      end
      system_active = system_active - 1
      callback({ code = 0, stdout = stdout, stderr = "" })
    end)
    return {
      kill = function()
        if not cancelled then
          cancelled = true
          system_active = system_active - 1
        end
      end,
    }
  end
  setup_ibudo(endpoint_a.path)
  local initial_register = wait_for(endpoint_a.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(initial_register, "missing endpoint A registration")
  assert_true(vim.wait(1000, function()
    return vim.env.IBUDO_WORKSPACE_ID == "workspace-initial"
  end, 10), "initial tmux startup should commit its validated route")
  local instance_id = initial_register.request.source.instance_id
  local rpc_address = initial_register.request.intent.payload.rpc_address
  system_calls = {}

  vim.api.nvim_exec_autocmds("DirChanged", {})
  vim.api.nvim_exec_autocmds("DirChanged", {})
  assert_true(vim.wait(1000, function()
    return #delayed_endpoint_a_clients == 2
  end, 10), "endpoint A should retain two delayed active-route responses")

  local endpoint_b = start_server(function(request)
    if request.intent.kind == "context.current" then
      return { ok = true, data = { context_generation = 9 } }
    end
    if request.intent.kind == "tool_context.nvim.register" then
      return function(client)
        pending_registration_client = client
      end
    end
    return { ok = true, data = { context_generation = 10 } }
  end)
  binding_socket = endpoint_b.path
  binding_overrides = nil

  vim.cmd.IbudoRegister()

  assert_true(vim.wait(1000, function()
    return pending_registration_client ~= nil
  end, 10), "candidate registration should be staged before acknowledgement")
  assert_equal(vim.env.IBUDO_APP_BOOT_ID, "boot-1", "candidate route must not mutate environment before acknowledgement")
  assert_equal(vim.env.IBUDO_SOCKET_PATH, endpoint_a.path, "failed active route must remain committed during handshake")

  local endpoint_a_request_count = #endpoint_a.requests
  vim.api.nvim_exec_autocmds("DirChanged", {})
  vim.cmd.IbudoRegister()
  assert_true(vim.wait(100, function()
    return #endpoint_a.requests > endpoint_a_request_count
      or count_requests(endpoint_b.requests, "tool_context.nvim.update") > 0
  end, 10) == false, "active-route lifecycle must remain suspended during candidate registration")

  local registration_client = pending_registration_client
  pending_registration_client = nil
  registration_client:write(encode({ ok = true, data = { context_generation = 10 } }))
  registration_client:shutdown(function()
    if not registration_client:is_closing() then
      registration_client:close()
    end
  end)

  local rebound_register = wait_for(endpoint_b.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end, 2000)
  assert_true(rebound_register, "missing endpoint B registration")
  assert_true(vim.wait(2000, function()
    return vim.env.IBUDO_APP_BOOT_ID == "boot-2"
  end, 10), "accepted candidate should commit environment")

  vim.api.nvim_exec_autocmds("DirChanged", {})
  local rebound_update = wait_for(endpoint_b.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.update"
      and entry.request.address.app_boot_id == "boot-2"
  end)
  assert_true(rebound_update, "lifecycle updates should resume on the acknowledged candidate route")

  local delayed_responses = {
    { ok = true, data = { context_generation = 77 } },
    {
      ok = false,
      error = {
        code = "stale_request",
        diagnostic_code = "app_boot_id_mismatch",
      },
    },
  }
  for index, client in ipairs(delayed_endpoint_a_clients) do
    client:write(encode(delayed_responses[index]))
    client:shutdown(function()
      if not client:is_closing() then
        client:close()
      end
    end)
  end
  assert_true(vim.wait(250, function()
    return #system_calls > 2 or count_requests(endpoint_b.requests, "tool_context.nvim.register") > 1
  end, 10) == false, "delayed endpoint A callbacks must not restart recovery")

  assert_equal(rebound_register.request.source.instance_id, instance_id, "recovery must preserve Neovim instance identity")
  assert_equal(rebound_register.request.intent.payload.rpc_address, rpc_address, "recovery must preserve Neovim RPC address")
  assert_equal(rebound_register.request.address.app_boot_id, "boot-2", "candidate context must use the new boot")
  assert_equal(rebound_register.request.address.context_generation, 9, "candidate registration must use refreshed generation")
  assert_equal(rebound_register.request.intent.payload.tmux_identity.tmux_pane, "%3", "registration must include Neovim tmux identity")
  assert_equal(
    rebound_register.request.intent.payload.tmux_identity.pane_tty,
    "/dev/ttys777",
    "registration must include the validated pane proof"
  )
  assert_true(
    rebound_register.request.intent.payload.tmux_identity.tmux == nil,
    "registration must use the explicit tmux identity contract"
  )
  local recovery = rebound_register.request.intent.payload.recovery
  assert_true(type(recovery) == "table", "rebound registration must report its recovery transition")
  assert_equal(recovery.reason, "app_boot_id_mismatch", "recovery trace must use the real trigger")
  assert_equal(recovery.attempt, 1, "recovery trace must use the real attempt")
  assert_equal(
    recovery.binding_epoch,
    string.rep("a", 64),
    "recovery trace must use the accepted candidate epoch"
  )
  assert_equal(count_requests(endpoint_b.requests, "tool_context.nvim.register"), 1, "stale route callbacks must not duplicate registration")
  assert_equal(maximum_system_active, 1, "recovery must keep one binding query in flight")
  assert_equal(#system_calls, 2, "stale route callbacks must not start another binding query")
  assert_equal(system_calls[1][2], "identity", "recovery should query the versioned pane binding")

  local rebound_heartbeat = wait_for(endpoint_b.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.heartbeat"
      and entry.request.address.app_boot_id == "boot-2"
  end, 6200)
  assert_true(rebound_heartbeat, "heartbeat should resume only on the recovered route")
  assert_equal(rebound_heartbeat.request.address.context_generation, 10, "heartbeat must use acknowledged registration generation")
  assert_equal(vim.env.IBUDO_SOCKET_PATH, endpoint_b.path, "stale endpoint A callbacks must not replace B route")

  require("ibudo").unload()
  endpoint_a.close()
  endpoint_b.close()
  vim.system = original_system
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
end

local function run_same_boot_instance_replacement_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local original_system = vim.system
  local system_calls = {}

  vim.env.TMUX = "/private/tmp/tmux-test/default,43210,0"
  vim.env.TMUX_PANE = "%3"

  local endpoint = start_server(function(request)
    if request.intent.kind == "tool_context.nvim.update" then
      return {
        ok = false,
        error = {
          code = "stale_request",
          diagnostic_code = "nvim_instance_mismatch",
        },
      }
    end
    return lifecycle_handler(request)
  end)
  vim.system = function(argv, _, callback)
    system_calls[#system_calls + 1] = vim.deepcopy(argv)
    local stdout = argv[1] == "tmux"
        and "43210|%3|/dev/ttys777\n"
      or binding_json(endpoint.path)
    vim.schedule(function()
      callback({ code = 0, stdout = stdout, stderr = "" })
    end)
    return { kill = function() end }
  end

  setup_ibudo(endpoint.path)
  assert_true(wait_for(endpoint.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end), "missing same-boot initial registration")
  assert_true(vim.wait(1000, function()
    return vim.env.IBUDO_APP_BOOT_ID == "boot-2"
  end, 10), "same-boot test should await validated startup commit")
  local register_count = count_requests(endpoint.requests, "tool_context.nvim.register")
  local current_count = count_requests(endpoint.requests, "context.current")
  system_calls = {}

  vim.api.nvim_exec_autocmds("DirChanged", {})
  vim.api.nvim_exec_autocmds("DirChanged", {})
  vim.api.nvim_exec_autocmds("DirChanged", {})
  assert_true(vim.wait(1000, function()
    return count_requests(endpoint.requests, "tool_context.nvim.update") == 3
  end, 10), "missing repeated same-boot replacement diagnostics")
  assert_true(vim.wait(1000, function()
    return #system_calls == 2
  end, 10), "same-boot mismatch should inspect one validated pane binding")
  assert_equal(system_calls[1][2], "identity", "same-boot mismatch should use bounded binding discovery")
  assert_equal(count_requests(endpoint.requests, "context.current"), current_count, "same-boot mismatch must not handshake")
  assert_equal(count_requests(endpoint.requests, "tool_context.nvim.register"), register_count, "same-boot mismatch must not reclaim")

  vim.api.nvim_exec_autocmds("DirChanged", {})
  assert_true(vim.wait(1000, function()
    return count_requests(endpoint.requests, "tool_context.nvim.update") == 4
  end, 10), "same-boot mismatch discovery must leave lifecycle active")
  assert_true(vim.wait(200, function()
    return #system_calls > 2 or count_requests(endpoint.requests, "tool_context.nvim.register") > register_count
  end, 10) == false, "same-boot mismatch must not repeat discovery or registration")

  require("ibudo").unload()
  endpoint.close()
  vim.system = original_system
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
end

local function run_new_boot_instance_mismatch_rebind_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local original_system = vim.system
  local system_calls = {}
  local binding_socket
  local binding_overrides

  vim.env.TMUX = "/private/tmp/tmux-test/default,43210,0"
  vim.env.TMUX_PANE = "%3"

  local endpoint_a = start_server(function(request)
    if request.intent.kind == "tool_context.nvim.update" then
      return {
        ok = false,
        error = {
          code = "stale_request",
          diagnostic_code = "nvim_instance_mismatch",
        },
      }
    end
    return lifecycle_handler(request)
  end)
  local endpoint_b = start_server(function(request)
    if request.intent.kind == "context.current" then
      return { ok = true, data = { context_generation = 9 } }
    end
    return { ok = true, data = { context_generation = 10 } }
  end)
  binding_socket = endpoint_a.path
  binding_overrides = { app_boot_id = "boot-2" }

  vim.system = function(argv, _, callback)
    system_calls[#system_calls + 1] = vim.deepcopy(argv)
    local stdout = argv[1] == "tmux"
        and "43210|%3|/dev/ttys777\n"
      or binding_json(binding_socket, nil, binding_overrides)
    vim.schedule(function()
      callback({ code = 0, stdout = stdout, stderr = "" })
    end)
    return { kill = function() end }
  end

  setup_ibudo(endpoint_a.path)
  local initial_register = wait_for(endpoint_a.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end)
  assert_true(initial_register, "missing new-boot mismatch initial registration")
  assert_true(vim.wait(1000, function()
    return vim.env.IBUDO_APP_BOOT_ID == "boot-2"
  end, 10), "new-boot mismatch test should await initial route commit")
  local instance_id = initial_register.request.source.instance_id
  local rpc_address = initial_register.request.intent.payload.rpc_address
  system_calls = {}
  binding_socket = endpoint_b.path
  binding_overrides = { app_boot_id = "boot-3" }

  vim.api.nvim_exec_autocmds("DirChanged", {})

  local rebound_register = wait_for(endpoint_b.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end, 2000)
  assert_true(rebound_register, "new-boot instance mismatch should register the current binding")
  assert_equal(rebound_register.request.source.instance_id, instance_id, "new-boot recovery must preserve instance identity")
  assert_equal(rebound_register.request.intent.payload.rpc_address, rpc_address, "new-boot recovery must preserve RPC identity")
  assert_equal(rebound_register.request.address.app_boot_id, "boot-3", "new-boot recovery must use proved binding boot")
  assert_true(vim.wait(1000, function()
    return vim.env.IBUDO_SOCKET_PATH == endpoint_b.path and vim.env.IBUDO_APP_BOOT_ID == "boot-3"
  end, 10), "new-boot recovery should commit the acknowledged route")
  assert_equal(#system_calls, 2, "new-boot mismatch should use one binding query and one pane proof")

  local rebound_heartbeat = wait_for(endpoint_b.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.heartbeat"
      and entry.request.address.app_boot_id == "boot-3"
  end, 6200)
  assert_true(rebound_heartbeat, "new-boot mismatch should resume heartbeat after registration")

  require("ibudo").unload()
  endpoint_a.close()
  endpoint_b.close()
  vim.system = original_system
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
end

local function run_instance_mismatch_invalid_binding_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local original_system = vim.system

  vim.env.TMUX = "/private/tmp/tmux-test/default,43210,0"
  vim.env.TMUX_PANE = "%3"

  for _, invalid in ipairs({
    { name = "malformed", value = "not-json" },
    { name = "ambiguous", value = binding_json("/tmp/one.sock") .. binding_json("/tmp/two.sock") },
  }) do
    local system_calls = {}
    local binding = nil
    local endpoint = start_server(function(request)
      if request.intent.kind == "tool_context.nvim.update" then
        return {
          ok = false,
          error = {
            code = "stale_request",
            diagnostic_code = "nvim_instance_mismatch",
          },
        }
      end
      return lifecycle_handler(request)
    end)
    vim.system = function(argv, _, callback)
      system_calls[#system_calls + 1] = vim.deepcopy(argv)
      local stdout = argv[1] == "tmux"
          and "43210|%3|/dev/ttys777\n"
        or binding or binding_json(endpoint.path)
      vim.schedule(function()
        callback({ code = 0, stdout = stdout, stderr = "" })
      end)
      return { kill = function() end }
    end

    setup_ibudo(endpoint.path)
    assert_true(wait_for(endpoint.requests, function(entry)
      return entry.request.intent.kind == "tool_context.nvim.register"
    end), invalid.name .. " test missing initial registration")
    assert_true(vim.wait(1000, function()
      return vim.env.IBUDO_APP_BOOT_ID == "boot-2"
    end, 10), invalid.name .. " test should await initial route commit")
    local register_count = count_requests(endpoint.requests, "tool_context.nvim.register")
    system_calls = {}
    binding = invalid.value

    vim.api.nvim_exec_autocmds("DirChanged", {})
    vim.api.nvim_exec_autocmds("DirChanged", {})
    assert_true(vim.wait(1000, function()
      return count_requests(endpoint.requests, "tool_context.nvim.update") == 2
    end, 10), invalid.name .. " mismatch diagnostics should be delivered")
    assert_true(vim.wait(1000, function()
      return #system_calls == 1
    end, 10), invalid.name .. " binding should fail before pane probing")
    assert_true(vim.wait(200, function()
      return #system_calls > 1 or count_requests(endpoint.requests, "tool_context.nvim.register") > register_count
    end, 10) == false, invalid.name .. " binding must fail closed without repeated escalation")

    require("ibudo").unload()
    endpoint.close()
  end

  vim.system = original_system
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
end

local function run_no_socket_startup_recovery_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local original_system = vim.system
  local system_calls = {}

  vim.env.TMUX = "/private/tmp/tmux-test/default,43210,0"
  vim.env.TMUX_PANE = "%3"

  local endpoint = start_server(function(request)
    if request.intent.kind == "context.current" then
      return { ok = true, data = { context_generation = 9 } }
    end
    return { ok = true, data = { context_generation = 10 } }
  end)

  vim.system = function(argv, _, callback)
    system_calls[#system_calls + 1] = vim.deepcopy(argv)
    local stdout = argv[1] == "tmux"
        and "43210|%3|/dev/ttys777\n"
      or binding_json(endpoint.path)
    vim.schedule(function()
      callback({ code = 0, stdout = stdout, stderr = "" })
    end)
    return { kill = function() end }
  end

  setup_ibudo(nil)

  local rebound_register = wait_for(endpoint.requests, function(entry)
    return entry.request.intent.kind == "tool_context.nvim.register"
  end, 2000)
  assert_true(rebound_register, "missing registration after no-socket startup recovery")
  assert_true(vim.wait(1000, function()
    return vim.env.IBUDO_SOCKET_PATH == endpoint.path
  end, 10), "no-socket startup should commit the recovered endpoint")
  assert_equal(#system_calls, 2, "no-socket startup should run one binding query and one pane probe")
  assert_equal(system_calls[1][2], "identity", "no-socket startup must query the pane-scoped binding")
  assert_equal(rebound_register.request.address.context_generation, 9, "no-socket registration must use current generation")

  require("ibudo").unload()
  endpoint.close()
  vim.system = original_system
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
end

local function run_pane_missing_registration_retry_test()
  local old_tmux = vim.env.TMUX
  local old_tmux_pane = vim.env.TMUX_PANE
  local original_system = vim.system
  local system_calls = {}
  local registration_count = 0

  vim.env.TMUX = "/private/tmp/tmux-test/default,43210,0"
  vim.env.TMUX_PANE = "%3"

  local endpoint = start_server(function(request)
    if request.intent.kind == "context.current" then
      return { ok = true, data = { context_generation = 9 } }
    end
    if request.intent.kind == "tool_context.nvim.register" then
      registration_count = registration_count + 1
      if registration_count == 1 then
        return {
          ok = false,
          error = {
            code = "stale_request",
            diagnostic_code = "nvim_tmux_pane_missing",
          },
        }
      end
      return { ok = true, data = { context_generation = 10 } }
    end
    return { ok = true, data = { context_generation = 10 } }
  end)

  vim.system = function(argv, _, callback)
    system_calls[#system_calls + 1] = vim.deepcopy(argv)
    local stdout = argv[1] == "tmux"
        and "43210|%3|/dev/ttys777\n"
      or binding_json(endpoint.path)
    vim.schedule(function()
      callback({ code = 0, stdout = stdout, stderr = "" })
    end)
    return { kill = function() end }
  end

  setup_ibudo(nil)

  assert_true(
    wait_for_request_count(endpoint.requests, "tool_context.nvim.register", 2, 3000),
    "pane-missing registration should retry with the later valid binding"
  )
  local registrations = {}
  for _, entry in ipairs(endpoint.requests) do
    if entry.request.intent.kind == "tool_context.nvim.register" then
      registrations[#registrations + 1] = entry.request
    end
  end
  assert_equal(
    registrations[2].source.instance_id,
    registrations[1].source.instance_id,
    "pane-missing retry must preserve Neovim instance identity"
  )
  assert_equal(
    registrations[2].intent.payload.rpc_address,
    registrations[1].intent.payload.rpc_address,
    "pane-missing retry must preserve Neovim RPC identity"
  )
  assert_true(vim.wait(1000, function()
    return vim.env.IBUDO_SOCKET_PATH == endpoint.path and vim.env.IBUDO_APP_BOOT_ID == "boot-2"
  end, 10), "pane-missing retry should commit only the acknowledged route")
  assert_equal(#system_calls, 4, "pane-missing retry should rediscover and re-probe the binding")

  require("ibudo").unload()
  endpoint.close()
  vim.system = original_system
  vim.env.TMUX = old_tmux
  vim.env.TMUX_PANE = old_tmux_pane
end

local ok, failure = xpcall(function()
  run_recovery_state_machine_test()
  run_recovery_rejection_and_cancellation_test()
  run_startup_pane_identity_isolation_test()
  run_same_boot_instance_replacement_test()
  run_new_boot_instance_mismatch_rebind_test()
  run_instance_mismatch_invalid_binding_test()
  run_same_process_rebind_test()
  run_no_socket_startup_recovery_test()
  run_pane_missing_registration_retry_test()
  run_empty_payload_test()
  run_rejected_action_test()
  run_no_socket_outside_tmux_fallback_test()
  run_rpc_open_file_fast_event_test()
  run_rpc_try_move_split_test()
  run_rpc_focus_edge_split_test()
  run_rpc_focus_edge_nearest_split_test()
  run_rpc_try_move_update_failure_reports_handled_test()
  run_rpc_try_move_stalled_update_reports_handled_test()
  run_rpc_focus_edge_no_target_test()
  run_rpc_malformed_payload_test()
end, debug.traceback)

if not ok then
  print(failure)
  vim.cmd.cquit()
end
