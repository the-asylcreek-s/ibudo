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

local function run_unavailable_endpoint_fallback_test()
  local source = vim.fn.tempname()
  local target = vim.fn.tempname()
  vim.fn.writefile({ "source" }, source)
  vim.fn.writefile({ "target" }, target)
  vim.cmd.edit(vim.fn.fnameescape(source))

  setup_ibudo(vim.fn.tempname() .. ".sock")
  local ok = pcall(vim.cmd.IbudoOpenPath, target)
  assert_true(ok, "IbudoOpenPath should preserve native fallback when endpoint is unavailable")

  assert_true(vim.wait(1000, function()
    return realpath(vim.api.nvim_buf_get_name(0)) == realpath(target)
  end, 10), "unavailable endpoint should open native fallback")

  require("ibudo").unload()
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

local ok, failure = xpcall(function()
  run_empty_payload_test()
  run_rejected_action_test()
  run_unavailable_endpoint_fallback_test()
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
