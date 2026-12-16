local M = {}

local uv = vim.uv or vim.loop
local recovery_module = require("ibudo.recovery")
local remote_module = require("ibudo.remote")
local comments = require("ibudo.comments")
local helper_only = false
local helper_open = false
local state = {
  loaded = false,
  socket_path = nil,
  app_boot_id = nil,
  workspace_id = nil,
  workspace_tab_id = nil,
  pane_id = nil,
  instance_id = nil,
  context_generation = nil,
  tmux_identity = nil,
  rpc_path = nil,
  rpc_server = nil,
  heartbeat_timer = nil,
  recovery = nil,
  route_revision = 0,
  active_roundtrips = {},
  lifecycle_failures = 0,
  lifecycle_suspended = false,
  instance_mismatch_checked_revision = nil,
  augroup = nil,
}

local capabilities = {
  "open_file_current_window",
  "open_file_vertical_split",
  "open_file_horizontal_split",
}

local begin_recovery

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

local function discover_control_socket()
  local namespace = vim.env.IBUDO_NAMESPACE
  if not namespace or namespace == "" or namespace == "." or namespace == ".." or namespace:find("/", 1, true) then
    return nil
  end
  local path = string.format("/tmp/ibudo-%d/%s/endpoint.json", uv.getuid(), namespace)
  local ok, record = pcall(function()
    return decode(table.concat(vim.fn.readfile(path), "\n"))
  end)
  local socket = ok and type(record) == "table" and record.socket_path
  if type(socket) == "string" and socket:sub(1, 1) == "/" then
    return socket
  end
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

local function route_value(route, key)
  if route then
    return route[key]
  end
  if key == "socket_path" then
    local socket = state.socket_path
    return socket and socket ~= "" and socket or discover_control_socket()
  end
  return state[key]
end

local function address(include_generation, route)
  local value = {
    window = "window:main",
    workspace = handle("workspace", route_value(route, "workspace_id")),
    workspace_tab = handle("tab", route_value(route, "workspace_tab_id")),
    pane = handle("pane", route_value(route, "pane_id")),
    origin_workspace = handle("workspace", route_value(route, "workspace_id")),
    origin_workspace_tab = handle("tab", route_value(route, "workspace_tab_id")),
    origin_pane = handle("pane", route_value(route, "pane_id")),
    app_boot_id = route_value(route, "app_boot_id"),
  }
  if include_generation and route_value(route, "context_generation") then
    value.context_generation = route_value(route, "context_generation")
  end
  return value
end

local function request(kind, payload, include_generation, route)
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
    address = address(include_generation, route),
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

local function route_is_current(route, revision)
  return state.loaded
    and revision == state.route_revision
    and (not route or route.route_revision == revision)
end

local function is_generation_mismatch(response)
  return response
    and response.error
    and response.error.diagnostic_code == "context_generation_mismatch"
end

local function response_diagnostic(response)
  return response and response.error and response.error.diagnostic_code
end

local function socket_roundtrip(payload, callback, route, retry_socket)
  local socket_path = retry_socket or route_value(route, "socket_path")
  local route_revision = route and route.route_revision or state.route_revision
  if not socket_path or socket_path == "" then
    vim.schedule(function()
      if not (route and route.deliver_stale_response) and not route_is_current(route, route_revision) then
        return
      end
      callback(false, nil, "Ibudo endpoint unavailable.", "transport")
      if not route and state.loaded and begin_recovery then
        begin_recovery("transport")
      end
    end)
    return { cancel = function() end }
  end

  local pipe = uv.new_pipe(false)
  local chunks = {}
  local finished = false
  local cancelled = false
  local retry
  local transport

  local function release()
    if transport then
      state.active_roundtrips[transport] = nil
    end
  end

  local function finish(ok, response, message, failure_kind)
    if finished then
      return
    end
    finished = true
    release()
    if pipe and not pipe:is_closing() then
      pipe:close()
    end
    vim.schedule(function()
      local current = route_is_current(route, route_revision)
      if cancelled or (not current and not (route and route.deliver_stale_response)) then
        return
      end
      if current and failure_kind == "transport" and not retry_socket then
        local replacement = discover_control_socket()
        if replacement and replacement ~= socket_path then
          retry = socket_roundtrip(payload, callback, route, replacement)
          return
        end
      end
      if not route then
        if retry_socket and ok then
          state.socket_path = retry_socket
        end
        update_generation(response)
      end
      callback(ok, response, message, failure_kind)
      if not ok and not route and state.loaded and begin_recovery then
        begin_recovery(failure_kind, response)
      end
    end)
  end

  pipe:connect(socket_path, function(connect_error)
    if connect_error then
      finish(false, nil, "Ibudo endpoint unavailable.", "transport")
      return
    end
    pipe:read_start(function(read_error, data)
      if read_error then
        finish(false, nil, "Ibudo response failed.", "transport")
        return
      end
      if data then
        chunks[#chunks + 1] = data
        return
      end
      local raw = table.concat(chunks)
      local ok, decoded = pcall(decode, raw)
      if not ok then
        finish(false, nil, "Ibudo response was invalid.", "transport")
        return
      end
      if decoded.ok then
        finish(true, decoded, nil)
        return
      end
      local error_detail = decoded.error or {}
      finish(
        false,
        decoded,
        error_detail.detail or error_detail.diagnostic_code or error_detail.code or "Ibudo rejected the request.",
        "rejected"
      )
    end)
    pipe:write(encode(payload))
    pipe:shutdown()
  end)
  transport = {
    cancel = function()
      cancelled = true
      finished = true
      if retry then retry.cancel() end
      release()
      if pipe and not pipe:is_closing() then
        pipe:close()
      end
    end,
  }
  if not route and payload.intent.kind ~= "tool_context.nvim.unregister" then
    state.active_roundtrips[transport] = true
  end
  return transport
end

local function cancel_active_roundtrips()
  local active = {}
  for transport in pairs(state.active_roundtrips) do
    active[#active + 1] = transport
  end
  for _, transport in ipairs(active) do
    transport.cancel()
  end
end

local function context_current(callback)
  local payload = request("context.current", nil, false)
  payload.intent.payload = nil
  socket_roundtrip(payload, callback)
end

local function lifecycle_payload(route)
  local payload = {
    cwd = cwd(),
    current_file = current_file(),
    buffers = buffer_paths(),
    rpc_address = state.rpc_path,
    capabilities = capabilities,
  }
  local tmux_identity = route_value(route, "tmux_identity")
  if tmux_identity then
    payload.tmux_identity = tmux_identity
  end
  if route and route.recovery then
    payload.recovery = route.recovery
  end
  return payload
end

local function send_lifecycle(kind, payload, retried, callback)
  if type(callback) ~= "function" then
    callback = nil
  end
  if state.lifecycle_suspended and kind ~= "tool_context.nvim.unregister" then
    if callback then
      callback(false)
    end
    return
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
    if ok then
      state.lifecycle_failures = 0
    elseif response_diagnostic(response) ~= "nvim_instance_mismatch" and not is_generation_mismatch(response) then
      state.lifecycle_failures = state.lifecycle_failures + 1
      if state.lifecycle_failures >= 3 and begin_recovery then
        begin_recovery("repeated_lifecycle_failure", response)
      end
    end
    if ok or retried or not is_generation_mismatch(response) then
      if callback then
        callback(ok, response)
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

local function register(callback)
  send_lifecycle("tool_context.nvim.register", lifecycle_payload(), false, callback)
end

local function update(callback)
  send_lifecycle("tool_context.nvim.update", lifecycle_payload(), false, callback)
end

local function heartbeat()
  local payload = vim.empty_dict()
  if state.tmux_identity then
    payload = { tmux_identity = state.tmux_identity }
  end
  send_lifecycle("tool_context.nvim.heartbeat", payload)
end

local function unregister()
  if not state.loaded then
    return
  end
  local payload = vim.empty_dict()
  if state.tmux_identity then
    payload = { tmux_identity = state.tmux_identity }
  end
  socket_roundtrip(request("tool_context.nvim.unregister", payload, false), function() end)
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
      vim.api.nvim_err_writeln("Ibudo: no file path to open.")
    end
    return
  end
  if helper_open then
    remote_module.open(resolved, function(ok, message)
      if not ok then report_ibudo_error(command_invoked, message) end
    end)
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

local function stop_heartbeat()
  if state.heartbeat_timer then
    state.heartbeat_timer:stop()
    state.heartbeat_timer:close()
    state.heartbeat_timer = nil
  end
end

local function start_heartbeat()
  if not state.loaded or state.heartbeat_timer then
    return
  end
  state.heartbeat_timer = uv.new_timer()
  state.heartbeat_timer:start(5000, 5000, vim.schedule_wrap(heartbeat))
end

local permanent_recovery_diagnostics = {
  nvim_instance_mismatch = true,
  nvim_tmux_identity_malformed = true,
  nvim_tmux_server_mismatch = true,
  nvim_tmux_proof_mismatch = true,
  nvim_surface_ambiguous = true,
}

local recovery_trigger_diagnostics = {
  app_boot_id_mismatch = true,
  nvim_tmux_route_unavailable = true,
  pane_not_found = true,
  pane_stale = true,
  nvim_instance_stale = true,
  nvim_provider_unavailable = true,
}

local recovery_reason_aliases = {
  nvim_tmux_route_unavailable = "route_unavailable",
}

local function recovery_disposition(response)
  if permanent_recovery_diagnostics[response_diagnostic(response)] then
    return "permanent"
  end
  return "transient"
end

local function recovery_handshake(candidate, callback)
  state.route_revision = state.route_revision + 1
  candidate.route_revision = state.route_revision
  local cancelled = false
  local transport
  local deadline = uv.new_timer()
  local function finish(ok, disposition)
    if cancelled then
      return
    end
    cancelled = true
    if deadline and not deadline:is_closing() then
      deadline:stop()
      deadline:close()
    end
    callback(ok, disposition)
  end
  deadline:start(5000, 0, vim.schedule_wrap(function()
    if transport then
      transport.cancel()
    end
    finish(false, "transient")
  end))
  local function register_candidate(generation_retries_remaining)
    transport = socket_roundtrip(request("context.current", nil, false, candidate), function(ok, response)
      if cancelled then
        return
      end
      if not ok then
        finish(false, recovery_disposition(response))
        return
      end
      local generation = response and response.data and response.data.context_generation
      if type(generation) ~= "number" or generation < 1 or generation ~= math.floor(generation) then
        finish(false, "transient")
        return
      end
      candidate.context_generation = generation
      transport = socket_roundtrip(
        request(
          "tool_context.nvim.register",
          lifecycle_payload(candidate),
          true,
          candidate
        ),
        function(registered, registration_response)
          if not registered then
            if is_generation_mismatch(registration_response) and generation_retries_remaining > 0 then
              register_candidate(generation_retries_remaining - 1)
              return
            end
            finish(false, recovery_disposition(registration_response))
            return
          end
          local registered_generation = registration_response
            and registration_response.data
            and registration_response.data.context_generation
          if
            type(registered_generation) ~= "number"
            or registered_generation < 1
            or registered_generation ~= math.floor(registered_generation)
          then
            finish(false, "transient")
            return
          end
          candidate.context_generation = registered_generation
          finish(true)
        end,
        candidate
      )
    end, candidate)
  end
  register_candidate(3)
  return {
    cancel = function()
      cancelled = true
      if deadline and not deadline:is_closing() then
        deadline:stop()
        deadline:close()
      end
      if transport then
        transport.cancel()
      end
    end,
  }
end

local function commit_recovered_route(candidate)
  if not route_is_current(candidate, candidate.route_revision) then
    return
  end
  state.route_revision = state.route_revision + 1
  state.socket_path = candidate.socket_path
  state.app_boot_id = candidate.app_boot_id
  state.workspace_id = candidate.workspace_id
  state.workspace_tab_id = candidate.workspace_tab_id
  state.pane_id = candidate.pane_id
  state.context_generation = candidate.context_generation
  state.tmux_identity = candidate.tmux_identity
  state.lifecycle_failures = 0
  state.lifecycle_suspended = false
  state.instance_mismatch_checked_revision = nil
  vim.env.IBUDO_SOCKET_PATH = candidate.socket_path
  vim.env.IBUDO_APP_BOOT_ID = candidate.app_boot_id
  vim.env.IBUDO_WORKSPACE_ID = candidate.workspace_id
  vim.env.IBUDO_WORKSPACE_TAB_ID = candidate.workspace_tab_id
  vim.env.IBUDO_PANE_ID = candidate.pane_id
  start_heartbeat()
end

local function recovery_helper_path()
  local source = debug.getinfo(1, "S").source:sub(2)
  local plugin_root = vim.fn.fnamemodify(source, ":p:h:h:h")
  return vim.fs.normalize(plugin_root .. "/../ibudo-tmux/bin/ibudo-tmux")
end

local function configure_recovery()
  -- The ibudo-tmux helper is no longer shipped; without it there is no route to recover.
  local helper_path = recovery_helper_path()
  if (vim.uv or vim.loop).fs_stat(helper_path) == nil then
    return
  end
  state.recovery = recovery_module.new({
    tmux = vim.env.TMUX,
    pane = vim.env.TMUX_PANE,
    helper_path = helper_path,
    decode = decode,
    handshake = recovery_handshake,
    commit = commit_recovered_route,
    candidate_disposition = function(candidate, reason)
      if reason == "nvim_instance_mismatch" and candidate.app_boot_id == state.app_boot_id then
        return "current_binding"
      end
      return "accept"
    end,
    on_candidate = function(_, reason)
      if reason == "nvim_instance_mismatch" then
        state.lifecycle_suspended = true
        stop_heartbeat()
      end
    end,
  })
end

local function begin_initial_registration()
  if state.recovery and vim.env.TMUX_PANE and vim.env.TMUX_PANE ~= "" then
    state.lifecycle_suspended = true
    state.recovery:start("startup")
    return
  end
  context_current(function(ok)
    if ok then
      register(function(registered)
        if registered then
          start_heartbeat()
        end
      end)
    end
  end)
end

begin_recovery = function(failure_kind, response)
  if not state.loaded or not state.recovery then
    return
  end
  local diagnostic = response_diagnostic(response)
  local instance_mismatch = diagnostic == "nvim_instance_mismatch"
  if instance_mismatch and state.instance_mismatch_checked_revision == state.route_revision then
    return
  end
  local should_start = failure_kind == "transport"
    or failure_kind == "repeated_lifecycle_failure"
    or instance_mismatch
    or recovery_trigger_diagnostics[diagnostic]
  if not should_start then
    return
  end
  if state.recovery:is_running() then
    return
  end
  local reason = recovery_reason_aliases[diagnostic]
    or recovery_module.reason_code(diagnostic)
    or recovery_module.reason_code(failure_kind)
  if reason and state.recovery:start(reason) then
    if instance_mismatch then
      state.instance_mismatch_checked_revision = state.route_revision
    else
      state.lifecycle_suspended = true
      stop_heartbeat()
    end
  end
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

local function capture_comment_transport()
  if not state.loaded or not state.context_generation or state.lifecycle_suspended then
    return nil, "comment endpoint is not registered."
  end
  local route = {}
  for _, key in ipairs({ "socket_path", "app_boot_id", "workspace_id", "workspace_tab_id", "pane_id",
    "route_revision" }) do
    route[key] = route_value(nil, key)
  end
  route.deliver_stale_response = true
  local envelope = action_request("tool.nvim.add_comment", {})
  envelope.address.context_generation = nil
  return function(payload, callback)
    if not route_is_current(route, route.route_revision) then
      callback(false, "captured comment owner is no longer available")
      return
    end
    local captured = vim.deepcopy(envelope)
    captured.intent.payload = payload
    socket_roundtrip(captured, function(ok, _, message) callback(ok, message) end, route)
  end
end

function M.comment_operator()
  return comments.comment_operator()
end

function M.comment_line()
  return comments.comment_line()
end

local function register_open_commands()
  vim.api.nvim_create_user_command("IbudoOpenCurrent", M.open_current, {})
  vim.api.nvim_create_user_command("IbudoOpenPath", function(command)
    M.open_path(command.args)
  end, { nargs = 1, complete = "file" })
  vim.api.nvim_create_user_command("IbudoOpenUnderCursor", M.open_under_cursor, {})
  vim.api.nvim_create_user_command("IbudoOpenSelection", M.open_selection, { range = true })
end

function M.setup()
  if state.loaded then
    return
  end
  local remote_helper, dual, helper_comments, supports_open = remote_module.helper()
  helper_open = remote_helper ~= nil and (not dual or supports_open == true)
  register_open_commands()
  if remote_helper and not dual then
    remote_module.setup(remote_helper)
    comments.setup({ capture = remote_module.capture_comment_transport })
    helper_only = true
    state.loaded = true
    return
  end
  state.socket_path = vim.env.IBUDO_SOCKET_PATH
  state.app_boot_id = vim.env.IBUDO_APP_BOOT_ID
  state.workspace_id = vim.env.IBUDO_WORKSPACE_ID
  state.workspace_tab_id = vim.env.IBUDO_WORKSPACE_TAB_ID
  state.pane_id = vim.env.IBUDO_PANE_ID
  state.instance_id = "nvim-" .. tostring(uv.os_getpid()) .. "-" .. tostring(uv.now())
  state.context_generation = nil
  state.tmux_identity = nil
  state.route_revision = state.route_revision + 1
  state.lifecycle_failures = 0
  state.lifecycle_suspended = false
  state.instance_mismatch_checked_revision = nil
  state.loaded = true

  start_rpc_server()
  configure_recovery()

  state.augroup = vim.api.nvim_create_augroup("IbudoNvim", { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "DirChanged" }, {
    group = state.augroup,
    callback = update,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = state.augroup,
    callback = M.unload,
  })

  vim.api.nvim_create_user_command("IbudoRegister", function()
    register()
  end, {})
  vim.api.nvim_create_user_command("IbudoUnregister", M.unload, {})


  comments.setup({ capture = helper_comments and remote_module.capture_comment_transport or capture_comment_transport })
  begin_initial_registration()
  if remote_helper then
    remote_module.setup(remote_helper)
  end
end

function M.unload()
  helper_open = false
  comments.unload()
  remote_module.unload()
  if helper_only then
    helper_only = false
    state.loaded = false
    return
  end
  cancel_active_roundtrips()
  unregister()
  state.loaded = false
  state.route_revision = state.route_revision + 1
  state.lifecycle_suspended = false
  state.instance_mismatch_checked_revision = nil
  stop_heartbeat()
  if state.recovery then
    state.recovery:stop("unload")
    state.recovery = nil
  end
  if state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.augroup)
    state.augroup = nil
  end
  if state.rpc_server and not state.rpc_server:is_closing() then
    state.rpc_server:close()
  end
  state.rpc_server = nil
  if state.rpc_path then
    pcall(uv.fs_unlink, state.rpc_path)
    state.rpc_path = nil
  end
end

return M
