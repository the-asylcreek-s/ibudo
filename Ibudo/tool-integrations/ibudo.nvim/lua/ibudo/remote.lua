local M = {}
local uv = vim.uv or vim.loop
local active
local dev_directory = vim.fn.expand("~/.ibudo/integrations/dev/ibudo.nvim")
local dev_root = (uv.fs_realpath(dev_directory) or dev_directory) .. "/"
local script = debug.getinfo(1, "S").source:sub(2)
local source = uv.fs_realpath(script) or script
local debug_plugin = source:sub(1, #dev_root) == dev_root
local active_debug_route

local function helper_environment(debug_route)
  if debug_route == nil then
    if active_debug_route ~= nil then
      debug_route = active_debug_route
    else
      debug_route = debug_plugin or (not vim.env.TMUX and vim.env.IBUDO_REMOTE_TOOL_DEBUG == "1")
    end
  end
  return { IBUDO_REMOTE_TOOL_DEBUG = debug_route and "1" or "" }
end

local function tmux_helper_candidates(env_helper)
  local preferred_debug = debug_plugin
  local preferred_path = vim.fn.expand(preferred_debug and "~/.ibudo/dev/tool-helper" or "~/.ibudo/tool-helper")
  local fallback_path = vim.fn.expand(preferred_debug and "~/.ibudo/tool-helper" or "~/.ibudo/dev/tool-helper")
  local candidates = {}
  local primary_path = vim.fn.executable(preferred_path) == 1 and preferred_path or env_helper
  if primary_path and primary_path ~= "" and vim.fn.executable(primary_path) == 1 then
    candidates[#candidates + 1] = { path = primary_path, debug = preferred_debug }
  end
  if fallback_path ~= primary_path and vim.fn.executable(fallback_path) == 1 then
    candidates[#candidates + 1] = { path = fallback_path, debug = not preferred_debug }
  end
  return candidates
end

function M.helper()
  local helper = vim.env.IBUDO_REMOTE_TOOL_HELPER
  local dual_helper = vim.env.IBUDO_REMOTE_TOOL_DUAL_HELPER
  if vim.env.TMUX and vim.env.TMUX_PANE then
    local unavailable_fallback
    for _, candidate in ipairs(tmux_helper_candidates(helper or dual_helper)) do
      local options = { text = true, env = helper_environment(candidate.debug) }
      local mode = vim.system({ candidate.path, "internal-tool-route-mode" }, options):wait(2000)
      if mode.code == 0 then
        if mode.stdout == "dual-comments-open" then
          active_debug_route = candidate.debug
          return candidate.path, true, true, true
        end
        if mode.stdout == "dual-comments" then
          active_debug_route = candidate.debug
          return candidate.path, true, true
        end
        if mode.stdout == "dual" or mode.stdout == "remote" then
          active_debug_route = candidate.debug
          return candidate.path, mode.stdout == "dual"
        end
        if mode.stdout == "unavailable" and not vim.env.IBUDO_SOCKET_PATH and not unavailable_fallback then
          unavailable_fallback = candidate
        end
      else
        local probe = vim.system({ candidate.path, "internal-tool-route" }, options):wait(2000)
        if probe.code ~= 4 then
          active_debug_route = candidate.debug
          return candidate.path
        end
      end
    end
    if unavailable_fallback then
      active_debug_route = unavailable_fallback.debug
      return unavailable_fallback.path
    end
    active_debug_route = nil
    return nil
  end
  active_debug_route = nil
  if dual_helper and dual_helper ~= "" then
    return dual_helper, true, vim.env.IBUDO_REMOTE_TOOL_COMMENTS == "1", vim.env.IBUDO_REMOTE_TOOL_OPEN == "1"
  end
  if helper and helper ~= "" then
    return helper
  end
end

local function absolute_path(value)
  return type(value) == "string" and #value > 1 and value:sub(1, 1) == "/" and not value:find("[%z\r\n]")
end

local function foreground_process()
  local candidate
  for _, ui in ipairs(vim.api.nvim_list_uis()) do
    local info = vim.api.nvim_get_chan_info(ui.chan)
    local client = info.client
    if
      ui.stdin_tty
      and ui.stdout_tty
      and info.stream == "stdio"
      and client
      and client.name == "nvim-tui"
      and client.type == "ui"
    then
      local pid = client.attributes and client.attributes.pid
      if type(pid) == "number" and pid > 0 then
        if candidate then
          return 0
        end
        candidate = pid
      end
    end
  end
  return candidate or 0
end

local function context(session, open_path)
  -- Include an explicit open target even if it has no Neovim buffer.
  local buffers = open_path and { open_path } or {}
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buffer)
    if #buffers < 16 and vim.bo[buffer].buftype == "" and absolute_path(name) and name ~= open_path then
      buffers[#buffers + 1] = name
    end
  end
  local current = vim.api.nvim_buf_get_name(0)
  if vim.bo.buftype ~= "" or not absolute_path(current) then
    current = nil
  end
  local request = {
    method = "tool.register",
    address = { toolKind = "nvim", toolInstanceID = session.instance, toolGeneration = session.generation },
    rpcPath = session.rpc_path,
    processID = vim.fn.getpid(),
    foregroundProcessID = foreground_process(),
    tmuxPaneID = vim.env.TMUX_PANE,
    cwd = vim.fn.getcwd(),
    buffers = buffers,
    currentFile = current,
  }
  local registration = session.registration
  if registration then
    session.sequence = session.sequence + 1
    request.method = "tool.context.update"
    request.rpcPath, request.processID, request.tmuxPaneID = nil, nil, nil
    request.address = registration.address
    request.registrationID = registration.registrationID
    request.registrationGeneration = registration.registrationGeneration
    request.capabilityID = registration.capabilityID
    request.sequence = session.sequence
  end
  return request
end

local function reset_registration(session)
  session.registration = nil
  session.generation = session.generation + 1
  session.sequence = 0
end

local function report(session, open_path)
  if active ~= session or session.job then
    return
  end
  local request = context(session, open_path)
  local output = {}
  local started, job = pcall(vim.fn.jobstart, { session.helper, "internal-tool-report" }, {
    env = helper_environment(),
    stdout_buffered = true,
    on_stdout = function(_, lines)
      output = lines
    end,
    on_exit = function(_, code)
      vim.schedule(function()
        if active ~= session then
          return
        end
        session.job = nil
        if code ~= 0 then
          reset_registration(session)
          return
        end
        if not session.registration then
          local ok, value = pcall(vim.json.decode, table.concat(output, "\n"))
          if ok and type(value) == "table" and value.registrationID then
            session.registration = value
          else
            reset_registration(session)
          end
        end
      end)
    end,
  })
  if not started or job <= 0 then
    return
  end
  session.job = job
  vim.fn.chansend(job, vim.json.encode(request))
  vim.fn.chanclose(job, "stdin")
end

local function capture_transport(open_path)
  local session = active
  if not session then return nil, "remote Neovim registration unavailable." end
  -- Finish the current report and publish this buffer before capturing its owner.
  if session.job and not vim.wait(2000, function() return not session.job end, 10) then
    return nil, "remote context report is still pending."
  end
  report(session, open_path)
  if not vim.wait(2000, function() return not session.job end, 10)
    or active ~= session or not session.registration then
    return nil, "remote Neovim registration unavailable."
  end
  local registration = vim.deepcopy(session.registration)
  return function(payload, callback)
    if session.job and not vim.wait(2000, function() return not session.job end, 10) then
      callback(false, "remote context report is still pending.")
      return
    end
    if active ~= session or not session.registration
      or session.registration.registrationID ~= registration.registrationID then
      callback(false, "remote Neovim owner changed; retry the command.")
      return
    end
    session.sequence = session.sequence + 1
    local request = {
      method = open_path and "tool.nvim.open_in_ibudo" or "tool.nvim.comment",
      address = registration.address,
      registrationID = registration.registrationID,
      registrationGeneration = registration.registrationGeneration,
      capabilityID = registration.capabilityID, sequence = session.sequence,
      comment = payload, absoluteRemotePath = open_path,
    }
    local output, errors = {}, {}
    local job = vim.fn.jobstart({ session.helper, "internal-tool-report" }, {
      env = helper_environment(),
      stdout_buffered = true, stderr_buffered = true,
      on_stdout = function(_, lines) output = lines end,
      on_stderr = function(_, lines) errors = lines end,
      on_exit = function(_, code)
        vim.schedule(function()
          session.job = nil
          local ok, value = pcall(vim.json.decode, table.concat(output, "\n"))
          local accepted = code == 0 and ok and type(value) == "table" and value.status == "ok"
          if open_path and active == session then report(session) end
          callback(accepted, accepted and nil or table.concat(errors, " "))
        end)
      end,
    })
    if job <= 0 then
      session.sequence = session.sequence - 1
      callback(false, "remote tool helper could not start.")
      return
    end
    session.job = job
    vim.fn.chansend(job, vim.json.encode(request))
    vim.fn.chanclose(job, "stdin")
  end
end

function M.capture_comment_transport()
  return capture_transport()
end

function M.open(path, callback)
  local send, error_message = capture_transport(path)
  if not send then
    callback(false, error_message)
    return
  end
  send(nil, callback)
end

function M.setup(helper)
  if active then
    return
  end
  local rpc_path = vim.v.servername
  if rpc_path == "" then
    rpc_path = vim.fn.serverstart()
  end
  local session = {
    helper = helper,
    rpc_path = rpc_path,
    instance = tostring(vim.fn.getpid()) .. "-" .. ("%.0f"):format(uv.hrtime()),
    generation = 1,
    sequence = 0,
    timer = uv.new_timer(),
    augroup = vim.api.nvim_create_augroup("IbudoRemoteNvim", { clear = true }),
  }
  active = session
  session.timer:start(
    0,
    5000,
    vim.schedule_wrap(function()
      report(session)
    end)
  )
  vim.api.nvim_create_autocmd({ "DirChanged", "BufEnter", "BufFilePost", "BufWritePost" }, {
    group = session.augroup,
    callback = function()
      report(session)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = session.augroup,
    once = true,
    callback = function()
      require("ibudo").unload()
    end,
  })
end

function M.unload()
  local session = active
  if not session then
    return
  end
  session.timer:stop()
  session.timer:close()
  vim.api.nvim_del_augroup_by_id(session.augroup)
  if session.job then
    vim.wait(2000, function()
      return session.job == nil
    end, 10)
  end
  active = nil
  if session.job then
    vim.fn.jobstop(session.job)
  end
  local registration = session.registration
  if not registration then
    return
  end
  local request = {
    method = "tool.unregister",
    address = registration.address,
    registrationID = registration.registrationID,
    registrationGeneration = registration.registrationGeneration,
    capabilityID = registration.capabilityID,
    sequence = session.sequence + 1,
  }
  local job = vim.fn.jobstart({ session.helper, "internal-tool-report" }, { env = helper_environment(), stdout_buffered = true })
  if job <= 0 then
    return
  end
  vim.fn.chansend(job, vim.json.encode(request))
  vim.fn.chanclose(job, "stdin")
  if vim.fn.jobwait({ job }, 2000)[1] == -1 then
    vim.fn.jobstop(job)
  end
end

return M
