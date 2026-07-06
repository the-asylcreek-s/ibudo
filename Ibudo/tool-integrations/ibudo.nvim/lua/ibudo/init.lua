local M = {}

local uv = vim.uv or vim.loop
local state = {
  loaded = false,
  socket_path = nil,
  app_boot_id = nil,
  workspace_id = nil,
  workspace_tab_id = nil,
  pane_id = nil,
  instance_id = nil,
  context_generation = nil,
  rpc_path = nil,
  rpc_server = nil,
  heartbeat_timer = nil,
  augroup = nil,
}

local capabilities = {
  "open_file_current_window",
  "open_file_vertical_split",
  "open_file_horizontal_split",
  "tool.nvim.try_move",
  "tool.nvim.focus_edge",
}

local handled_move_update_timeout_ms = 250

local function encode(value)
  if vim.json and vim.json.encode then
    return vim.json.encode(value)
  end
  return vim.fn.json_encode(value)
end

local function decode(value)
  if vim.json and vim.json.decode then
    return vim.json.decode(value)
  end
  return vim.fn.json_decode(value)
end

local function has_prefix(value, prefix)
  return type(value) == "string" and value:sub(1, #prefix) == prefix
end

local function handle(prefix, value)
  if not value or value == "" then
    return nil
  end
  if has_prefix(value, prefix .. ":") then
    return value
  end
  return prefix .. ":" .. value
end

local function now_request_id(kind)
  return "nvim-" .. kind:gsub("[^%w_%-]", "_") .. "-" .. tostring(uv.now())
end

local function normalized_path(path)
  if not path or path == "" or path:find("%z") then
    return nil
  end
  local expanded = vim.fn.fnamemodify(vim.fn.expand(path), ":p")
  if expanded == "" or expanded:find("%z") or has_prefix(expanded, "term://") then
    return nil
  end
  return vim.fs.normalize(expanded)
end

local function cwd()
  return normalized_path(vim.fn.getcwd())
end

local function current_file()
  local name = vim.api.nvim_buf_get_name(0)
  if name == "" then
    return nil
  end
  return normalized_path(name)
end

local function buffer_paths()
  local paths = {}
  local seen = {}
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buffer) then
      local name = vim.api.nvim_buf_get_name(buffer)
      local path = normalized_path(name)
      if path and not seen[path] then
        seen[path] = true
        paths[#paths + 1] = path
        if #paths >= 32 then
          break
        end
      end
    end
  end
  return paths
end

local function address(include_generation)
  local value = {
    window = "window:main",
    workspace = handle("workspace", state.workspace_id),
    workspace_tab = handle("tab", state.workspace_tab_id),
    pane = handle("pane", state.pane_id),
    origin_workspace = handle("workspace", state.workspace_id),
    origin_workspace_tab = handle("tab", state.workspace_tab_id),
    origin_pane = handle("pane", state.pane_id),
    app_boot_id = state.app_boot_id,
  }
  if include_generation and state.context_generation then
    value.context_generation = state.context_generation
  end
  return value
end

local function request(kind, payload, include_generation)
  return {
    protocol = "ibudo-control",
    schema_version = 1,
    request_id = now_request_id(kind),
    source = {
      kind = "helper",
      tool = "nvim",
      version = "0.1.0",
      instance_id = state.instance_id,
    },
    address = address(include_generation),
    intent = {
      kind = kind,
      payload = payload,
    },
  }
end

local function action_request(action_id, payload)
  return {
    protocol = "ibudo-control",
    schema_version = 1,
    request_id = now_request_id(action_id),
    source = {
      kind = "helper",
      tool = "nvim",
      version = "0.1.0",
      instance_id = state.instance_id,
    },
    address = address(true),
    intent = {
      kind = "action.run",
      action_id = action_id,
      payload = payload,
    },
  }
end

local function update_generation(response)
  if response and response.ok and response.data and response.data.context_generation then
    state.context_generation = math.floor(response.data.context_generation)
  end
end

local function is_generation_mismatch(response)
  return response
    and response.error
    and response.error.diagnostic_code == "context_generation_mismatch"
end

local function socket_roundtrip(payload, callback)
  if not state.socket_path or state.socket_path == "" then
    callback(false, nil, "Ibudo endpoint unavailable.")
    return
  end

  local pipe = uv.new_pipe(false)
  local chunks = {}
  local finished = false

  local function finish(ok, response, message)
    if finished then
      return
    end
    finished = true
    if pipe and not pipe:is_closing() then
      pipe:close()
    end
    vim.schedule(function()
      callback(ok, response, message)
    end)
  end

  pipe:connect(state.socket_path, function(connect_error)
    if connect_error then
      finish(false, nil, "Ibudo endpoint unavailable.")
      return
    end
    pipe:read_start(function(read_error, data)
      if read_error then
        finish(false, nil, "Ibudo response failed.")
        return
      end
      if data then
        chunks[#chunks + 1] = data
        return
      end
      local raw = table.concat(chunks)
      local ok, decoded = pcall(decode, raw)
      if not ok then
        finish(false, nil, "Ibudo response was invalid.")
        return
      end
      update_generation(decoded)
      if decoded.ok then
        finish(true, decoded, nil)
        return
      end
      local error_detail = decoded.error or {}
      finish(false, decoded, error_detail.detail or error_detail.diagnostic_code or error_detail.code or "Ibudo rejected the request.")
    end)
    pipe:write(encode(payload))
    pipe:shutdown()
  end)
end

local function context_current(callback)
  local payload = request("context.current", nil, false)
  payload.intent.payload = nil
  socket_roundtrip(payload, callback)
end

local function lifecycle_payload()
  return {
    cwd = cwd(),
    current_file = current_file(),
    buffers = buffer_paths(),
    rpc_address = state.rpc_path,
    capabilities = capabilities,
  }
end

local function send_lifecycle(kind, payload, retried, callback)
  if type(callback) ~= "function" then
    callback = nil
  end
  if not state.context_generation and kind ~= "tool_context.nvim.unregister" then
    context_current(function(ok)
      if ok then
        send_lifecycle(kind, payload, retried, callback)
      elseif callback then
        callback(false)
      end
    end)
    return
  end
  socket_roundtrip(request(kind, payload, kind ~= "tool_context.nvim.unregister"), function(ok, response)
    if ok or retried or not is_generation_mismatch(response) then
      if callback then
        callback(ok)
      end
      return
    end
    context_current(function(refreshed)
      if refreshed then
        send_lifecycle(kind, payload, true, callback)
      elseif callback then
        callback(false)
      end
    end)
  end)
end

local function register()
  send_lifecycle("tool_context.nvim.register", lifecycle_payload())
end

local function update(callback)
  send_lifecycle("tool_context.nvim.update", lifecycle_payload(), false, callback)
end

local function heartbeat()
  send_lifecycle("tool_context.nvim.heartbeat", vim.empty_dict())
end

local function unregister()
  if not state.loaded then
    return
  end
  socket_roundtrip(request("tool_context.nvim.unregister", vim.empty_dict(), false), function() end)
end

local function find_buffer(path)
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if normalized_path(vim.api.nvim_buf_get_name(buffer)) == path then
      return buffer
    end
  end
  return nil
end

local function open_buffer(path, mode)
  if mode == "vertical_split" then
    vim.cmd("vsplit")
  elseif mode == "horizontal_split" then
    vim.cmd("split")
  end

  local existing = find_buffer(path)
  if existing then
    vim.api.nvim_set_current_buf(existing)
  else
    vim.cmd.edit(vim.fn.fnameescape(path))
  end
end

local function movement_command(direction)
  if direction == "left" then
    return "h"
  elseif direction == "right" then
    return "l"
  elseif direction == "up" then
    return "k"
  elseif direction == "down" then
    return "j"
  end
  return nil
end

local function try_move_split(direction)
  local command = movement_command(direction)
  if not command then
    return nil
  end
  local before = vim.api.nvim_get_current_win()
  local ok_move = pcall(vim.cmd.wincmd, command)
  if not ok_move then
    return "unavailable"
  end
  if vim.api.nvim_get_current_win() == before then
    return "edge"
  end
  return "handled"
end

local function window_geometry(window)
  local position = vim.api.nvim_win_get_position(window)
  local height = vim.api.nvim_win_get_height(window)
  local width = vim.api.nvim_win_get_width(window)
  return {
    row = position[1],
    col = position[2],
    bottom = position[1] + height,
    right = position[2] + width,
    center_row = position[1] + height / 2,
    center_col = position[2] + width / 2,
  }
end

local function window_edge_score(window, direction, current_geometry)
  local geometry = window_geometry(window)
  if direction == "left" then
    return geometry.col, math.abs(geometry.center_row - current_geometry.center_row), window
  elseif direction == "right" then
    return -geometry.right, math.abs(geometry.center_row - current_geometry.center_row), window
  elseif direction == "up" then
    return geometry.row, math.abs(geometry.center_col - current_geometry.center_col), window
  elseif direction == "down" then
    return -geometry.bottom, math.abs(geometry.center_col - current_geometry.center_col), window
  end
  return nil, nil, window
end

local function focus_edge_split(direction)
  if not movement_command(direction) then
    return nil
  end
  local windows = vim.api.nvim_tabpage_list_wins(0)
  local current = vim.api.nvim_get_current_win()
  local current_geometry = window_geometry(current)
  local target
  local target_score
  local target_distance
  for _, window in ipairs(windows) do
    local config = vim.api.nvim_win_get_config(window)
    if config.relative == "" then
      local score, distance, tie_breaker = window_edge_score(window, direction, current_geometry)
      if
        score
        and (
          not target
          or score < target_score
          or (score == target_score and distance < target_distance)
          or (score == target_score and distance == target_distance and tie_breaker < target)
        )
      then
        target = window
        target_score = score
        target_distance = distance
      end
    end
  end
  if not target or target == current then
    return "edge"
  end
  vim.api.nvim_set_current_win(target)
  return "handled"
end

local function rpc_response(client, value)
  if client and not client:is_closing() then
    client:write(encode(value))
    client:shutdown(function()
      if not client:is_closing() then
        client:close()
      end
    end)
  end
end

local function schedule_rpc_response(client, value)
  vim.schedule(function()
    rpc_response(client, value)
  end)
end

local function respond_after_handled_move_update(client, result)
  local responded = false
  local timer = uv.new_timer()

  local function respond(updated)
    if responded then
      return
    end
    responded = true
    if timer and not timer:is_closing() then
      timer:stop()
      timer:close()
    end
    rpc_response(client, { ok = true, result = result, updated = updated })
  end

  update(function(updated)
    respond(updated)
  end)

  timer:start(handled_move_update_timeout_ms, 0, function()
    vim.schedule(function()
      respond(false)
    end)
  end)
end

local function handle_rpc_request(client, raw)
  local ok_decode, decoded = pcall(decode, raw)
  if not ok_decode or type(decoded) ~= "table" then
    rpc_response(client, { ok = false, code = "nvim_rpc_rejected", message = "Invalid nvim RPC request." })
    return
  end
  if decoded.instance_id ~= state.instance_id or handle("pane", state.pane_id) ~= handle("pane", decoded.pane_id) then
    rpc_response(client, { ok = false, code = "nvim_rpc_rejected", message = "Nvim request identity mismatch." })
    return
  end
  if decoded.kind == "tool.nvim.try_move" then
    local result = try_move_split(decoded.direction)
    if result then
      if result == "handled" then
        respond_after_handled_move_update(client, result)
      else
        rpc_response(client, { ok = true, result = result })
      end
    else
      rpc_response(client, { ok = false, code = "invalid_nvim_direction", message = "Nvim movement direction is invalid." })
    end
    return
  end
  if decoded.kind == "tool.nvim.focus_edge" then
    local result = focus_edge_split(decoded.direction)
    if result then
      if result == "handled" then
        respond_after_handled_move_update(client, result)
      else
        rpc_response(client, { ok = true, result = result })
      end
    else
      rpc_response(client, { ok = false, code = "invalid_nvim_direction", message = "Nvim edge direction is invalid." })
    end
    return
  end
  if decoded.kind ~= "tool.nvim.open_file" then
    rpc_response(client, { ok = false, code = "nvim_rpc_rejected", message = "Invalid nvim RPC request." })
    return
  end
  local path = normalized_path(decoded.path)
  if not path then
    rpc_response(client, { ok = false, code = "invalid_nvim_path", message = "Nvim file path is invalid." })
    return
  end
  local mode = decoded.mode or "current_window"
  if mode ~= "current_window" and mode ~= "vertical_split" and mode ~= "horizontal_split" then
    rpc_response(client, { ok = false, code = "invalid_nvim_open_mode", message = "Nvim open mode is invalid." })
    return
  end
  local ok_open, error_message = pcall(open_buffer, path, mode)
  if ok_open then
    rpc_response(client, { ok = true })
    update()
  else
    rpc_response(client, { ok = false, code = "nvim_rpc_rejected", message = tostring(error_message) })
  end
end

local function start_rpc_server()
  state.rpc_path = "/tmp/ibudo-nvim-" .. tostring(uv.os_getpid()) .. "-" .. state.instance_id:gsub("[^%w%-_]", "_") .. ".sock"
  pcall(uv.fs_unlink, state.rpc_path)
  local server = uv.new_pipe(false)
  local ok = server:bind(state.rpc_path)
  if not ok then
    state.rpc_path = nil
    return
  end
  server:listen(16, function(listen_error)
    local client = uv.new_pipe(false)
    server:accept(client)
    if listen_error then
      schedule_rpc_response(client, { ok = false, code = "nvim_rpc_unavailable", message = "Nvim RPC unavailable." })
      return
    end
    local chunks = {}
    client:read_start(function(read_error, data)
      if read_error then
        schedule_rpc_response(client, { ok = false, code = "nvim_rpc_rejected", message = "Nvim RPC read failed." })
        return
      end
      if data then
        chunks[#chunks + 1] = data
        return
      end
      local raw = table.concat(chunks)
      vim.schedule(function()
        handle_rpc_request(client, raw)
      end)
    end)
  end)
  state.rpc_server = server
end

local function resolve_candidate(raw)
  if raw and raw ~= "" then
    return normalized_path(raw)
  end
  return current_file()
end

local function path_under_cursor()
  return vim.fn.expand("<cfile>")
end

local function visual_selection()
  local start_pos = vim.fn.getpos("'<")
  local end_pos = vim.fn.getpos("'>")
  if start_pos[2] == 0 or end_pos[2] == 0 then
    return nil
  end
  local lines = vim.fn.getline(start_pos[2], end_pos[2])
  if type(lines) ~= "table" or #lines == 0 then
    return nil
  end
  lines[1] = lines[1]:sub(start_pos[3])
  lines[#lines] = lines[#lines]:sub(1, end_pos[3])
  return table.concat(lines, "\n"):match("^%s*(.-)%s*$")
end

local function native_fallback(path)
  if path then
    vim.cmd.edit(vim.fn.fnameescape(path))
  end
end

local function report_ibudo_error(command_invoked, message)
  if command_invoked then
    vim.api.nvim_err_writeln("Ibudo: " .. (message or "request failed."))
  end
end

local function fallback_or_report(resolved, command_invoked, response, message)
  if response then
    native_fallback(resolved)
    report_ibudo_error(command_invoked, message)
    return
  end
  native_fallback(resolved)
  if command_invoked then
    vim.api.nvim_err_writeln("Ibudo: endpoint unavailable.")
  end
end

local function open_in_ibudo(path, source_label, command_invoked, retried)
  local resolved = resolve_candidate(path)
  if not resolved then
    if command_invoked then
      vim.api.nvim_err_writeln("Ibudo: no local file path to open.")
    end
    return
  end
  if not state.context_generation then
    context_current(function(ok, response, message)
      if ok then
        open_in_ibudo(resolved, source_label, command_invoked, retried)
      else
        vim.schedule(function()
          fallback_or_report(resolved, command_invoked, response, message)
        end)
      end
    end)
    return
  end
  socket_roundtrip(action_request("tool.nvim.open_file_in_ibudo", {
    path = resolved,
    source_label = source_label,
  }), function(ok, response, message)
    if ok then
      return
    end
    if not retried and is_generation_mismatch(response) then
      context_current(function(refreshed, refresh_response, refresh_message)
        if refreshed then
          open_in_ibudo(resolved, source_label, command_invoked, true)
        else
          vim.schedule(function()
            fallback_or_report(resolved, command_invoked, refresh_response, refresh_message or message)
          end)
        end
      end)
      return
    end
    vim.schedule(function()
      fallback_or_report(resolved, command_invoked, response, message)
    end)
  end)
end

function M.open_current()
  open_in_ibudo(nil, "current_buffer", true)
end

function M.open_path(path)
  open_in_ibudo(path, "explicit_path", true)
end

function M.open_under_cursor()
  open_in_ibudo(path_under_cursor(), "path_under_cursor", true)
end

function M.open_selection()
  open_in_ibudo(visual_selection(), "selection", true)
end

function M.setup()
  if state.loaded then
    return
  end
  state.socket_path = vim.env.IBUDO_SOCKET_PATH
  state.app_boot_id = vim.env.IBUDO_APP_BOOT_ID
  state.workspace_id = vim.env.IBUDO_WORKSPACE_ID
  state.workspace_tab_id = vim.env.IBUDO_WORKSPACE_TAB_ID
  state.pane_id = vim.env.IBUDO_PANE_ID
  state.instance_id = "nvim-" .. tostring(uv.os_getpid()) .. "-" .. tostring(uv.now())
  state.loaded = true

  start_rpc_server()

  state.augroup = vim.api.nvim_create_augroup("IbudoNvim", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "DirChanged" }, {
    group = state.augroup,
    callback = update,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = state.augroup,
    callback = M.unload,
  })

  state.heartbeat_timer = uv.new_timer()
  state.heartbeat_timer:start(5000, 5000, vim.schedule_wrap(heartbeat))

  vim.api.nvim_create_user_command("IbudoRegister", register, {})
  vim.api.nvim_create_user_command("IbudoUnregister", M.unload, {})
  vim.api.nvim_create_user_command("IbudoOpenCurrent", M.open_current, {})
  vim.api.nvim_create_user_command("IbudoOpenPath", function(command)
    M.open_path(command.args)
  end, { nargs = 1, complete = "file" })
  vim.api.nvim_create_user_command("IbudoOpenUnderCursor", M.open_under_cursor, {})
  vim.api.nvim_create_user_command("IbudoOpenSelection", M.open_selection, { range = true })

  context_current(function(ok)
    if ok then
      register()
    end
  end)
end

function M.unload()
  unregister()
  state.loaded = false
  if state.heartbeat_timer then
    state.heartbeat_timer:stop()
    state.heartbeat_timer:close()
    state.heartbeat_timer = nil
  end
  if state.rpc_server and not state.rpc_server:is_closing() then
    state.rpc_server:close()
  end
  state.rpc_server = nil
  if state.rpc_path then
    pcall(uv.fs_unlink, state.rpc_path)
  end
end

return M
