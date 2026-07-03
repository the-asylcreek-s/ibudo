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
      client:write(encode(response))
      client:shutdown(function()
        if not client:is_closing() then
          client:close()
        end
      end)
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

local ok, failure = xpcall(function()
  run_empty_payload_test()
  run_rejected_action_test()
  run_unavailable_endpoint_fallback_test()
  run_rpc_open_file_fast_event_test()
end, debug.traceback)

if not ok then
  print(failure)
  vim.cmd.cquit()
end
