local M = {}

local uv = vim.uv or vim.loop
local Controller = {}
Controller.__index = Controller

local retry_delays_ms = { 1000, 2000, 4000, 8000 }
local maximum_output_bytes = 16384
local recovery_reason_codes = {
  endpoint_unavailable = true,
  route_unavailable = true,
  route_changed = true,
  startup = true,
  transport = true,
  repeated_lifecycle_failure = true,
  nvim_instance_mismatch = true,
  app_boot_id_mismatch = true,
  pane_not_found = true,
  pane_stale = true,
  nvim_instance_stale = true,
  nvim_provider_unavailable = true,
}

function M.reason_code(value)
  if type(value) == "string" and recovery_reason_codes[value] then
    return value
  end
  return nil
end

local function bounded(value, maximum)
  if type(value) ~= "string" or value == "" or #value > (maximum or 4096) then
    return nil
  end
  if value:find("[%z\1-\31\127]") then
    return nil
  end
  return value
end

local function parse_tmux_seed(raw, pane)
  if type(raw) ~= "string" then
    return nil
  end
  local socket_path, pid, index = raw:match("^([^,]+),([^,]+),([^,]+)$")
  if not bounded(socket_path) or socket_path:sub(1, 1) ~= "/" then
    return nil
  end
  if not pid or not pid:match("^%d+$") or tonumber(pid) <= 0 then
    return nil
  end
  if not index or not index:match("^%d+$") then
    return nil
  end
  if not pane or not pane:match("^%%%d+$") then
    return nil
  end
  return {
    raw = raw,
    socket_path = socket_path,
    server_pid = tonumber(pid),
    pane = pane,
  }
end

local function default_run(argv, callback)
  local process = vim.system(argv, { text = true, timeout = 2000 }, function(result)
    vim.schedule(function()
      callback(result.code or 1, result.stdout or "", result.stderr or "")
    end)
  end)
  return {
    cancel = function()
      pcall(process.kill, process, 15)
    end,
  }
end

local function default_defer(delay_ms, callback)
  local timer = uv.new_timer()
  timer:start(delay_ms, 0, vim.schedule_wrap(function()
    if not timer:is_closing() then
      timer:stop()
      timer:close()
    end
    callback()
  end))
  return {
    cancel = function()
      if not timer:is_closing() then
        timer:stop()
        timer:close()
      end
    end,
  }
end

local function valid_hex(value)
  return bounded(value, 64) and #value == 64 and value:match("^[0-9a-f]+$") ~= nil
end

local function decode_binding(raw, seed, decode)
  if type(raw) ~= "string" or raw == "" or #raw > maximum_output_bytes then
    return nil
  end
  local ok, binding = pcall(decode, raw)
  if not ok or type(binding) ~= "table" or binding.schema_version ~= 1 then
    return nil
  end
  if not valid_hex(binding.binding_epoch) or not valid_hex(binding.client_proof) then
    return nil
  end
  if binding.requested_pane ~= seed.pane or type(binding.ibudo) ~= "table" or type(binding.tmux) ~= "table" then
    return nil
  end
  local ibudo = binding.ibudo
  local tmux = binding.tmux
  local candidate = {
    socket_path = bounded(ibudo.socket_path),
    app_boot_id = bounded(ibudo.app_boot_id),
    workspace_id = bounded(ibudo.workspace_id),
    workspace_tab_id = bounded(ibudo.workspace_tab_id),
    pane_id = bounded(ibudo.pane_id),
    binding_epoch = binding.binding_epoch,
  }
  if not candidate.socket_path or candidate.socket_path:sub(1, 1) ~= "/" then
    return nil
  end
  if not candidate.app_boot_id or not candidate.workspace_id or not candidate.workspace_tab_id or not candidate.pane_id then
    return nil
  end
  if tmux.socket_path ~= seed.socket_path or tmux.server_pid ~= seed.server_pid then
    return nil
  end
  if tmux.pane ~= seed.pane then
    return nil
  end
  local client_name = bounded(tmux.client_name)
  local client_tty = bounded(tmux.client_tty)
  local pane_tty = bounded(tmux.pane_tty)
  if not client_name or not client_tty or client_tty:sub(1, 5) ~= "/dev/" then
    return nil
  end
  if not pane_tty or pane_tty:sub(1, 5) ~= "/dev/" then
    return nil
  end
  candidate.tmux_identity = {
    socket_path = seed.socket_path,
    server_pid = seed.server_pid,
    tmux_pane = seed.pane,
    client_name = client_name,
    client_tty = client_tty,
    pane_tty = pane_tty,
  }
  return candidate
end

local function pane_tty_from_probe(raw, seed)
  if type(raw) ~= "string" or #raw > 4096 then
    return nil
  end
  local row = raw:gsub("\n$", "")
  local pid, pane, pane_tty = row:match("^([^|]+)|([^|]+)|([^|]+)$")
  if tonumber(pid) ~= seed.server_pid or pane ~= seed.pane then
    return nil
  end
  if not bounded(pane_tty) or pane_tty:sub(1, 5) ~= "/dev/" then
    return nil
  end
  return pane_tty
end

function Controller:_clear_timer()
  if self.timer then
    self.timer.cancel()
    self.timer = nil
  end
end

function Controller:_clear_process()
  if self.process then
    self.process.cancel()
    self.process = nil
  end
end

function Controller:_clear_handshake()
  if self.handshake_handle then
    self.handshake_handle.cancel()
    self.handshake_handle = nil
  end
end

function Controller:_finish(reason)
  self.generation = self.generation + 1
  self.running = false
  self:_clear_timer()
  self:_clear_process()
  self:_clear_handshake()
  self.candidate = nil
  if self.on_stop then
    self.on_stop(reason)
  end
end

function Controller:stop(reason)
  self:_finish(reason or "cancelled")
end

function Controller:_retry(generation)
  if not self.running or generation ~= self.generation then
    return
  end
  self:_clear_timer()
  local delay = retry_delays_ms[math.min(self.attempt, #retry_delays_ms)]
  self.timer = self.defer(delay, function()
    self.timer = nil
    self:_attempt(generation)
  end)
end

function Controller:_probe_candidate(generation, candidate)
  local argv = {
    "tmux",
    "-S",
    self.seed.socket_path,
    "display-message",
    "-p",
    "-t",
    self.seed.pane,
    "#{pid}|#{pane_id}|#{pane_tty}",
  }
  self.process = self.run(argv, function(code, stdout)
    if not self.running or generation ~= self.generation then
      return
    end
    self.process = nil
    if code ~= 0 then
      self:_finish("producer_lost")
      return
    end
    local pane_tty = pane_tty_from_probe(stdout, self.seed)
    if not pane_tty then
      self:_finish("invalid_ownership")
      return
    end
    if not candidate then
      self:_retry(generation)
      return
    end
    if pane_tty ~= candidate.tmux_identity.pane_tty then
      self:_finish("invalid_ownership")
      return
    end
    if self.candidate_disposition then
      local disposition = self.candidate_disposition(candidate, self.reason)
      if disposition ~= "accept" then
        self:_finish(disposition or "rejected_candidate")
        return
      end
    end
    if self.on_candidate then
      self.on_candidate(candidate, self.reason)
    end
    candidate.recovery = {
      reason = self.reason,
      attempt = self.attempt,
      binding_epoch = candidate.binding_epoch,
      was_suspended = self.attempt > 1,
    }
    self.candidate = candidate
    self.handshake_handle = self.handshake(candidate, function(ok, disposition)
      if not self.running or generation ~= self.generation then
        return
      end
      self.handshake_handle = nil
      self.candidate = nil
      if ok then
        self.commit(candidate)
        self:_finish("rebound")
      elseif disposition == "permanent" then
        self:_finish("rejected")
      else
        self:_retry(generation)
      end
    end)
  end)
end

function Controller:_attempt(generation)
  if not self.running or generation ~= self.generation then
    return
  end
  self.attempt = self.attempt + 1
  local argv = { self.helper_path, "identity", "--pane", self.seed.pane }
  self.process = self.run(argv, function(code, stdout)
    if not self.running or generation ~= self.generation then
      return
    end
    self.process = nil
    if code ~= 0 then
      self:_finish("producer_lost")
      return
    end
    if stdout == "" then
      self:_probe_candidate(generation, nil)
      return
    end
    local candidate = decode_binding(stdout, self.seed, self.decode)
    if not candidate then
      self:_finish("invalid_binding")
      return
    end
    self:_probe_candidate(generation, candidate)
  end)
end

function Controller:start(reason)
  if self.running then
    return false
  end
  if not self.seed then
    return false
  end
  reason = M.reason_code(reason)
  if not reason then
    return false
  end
  self.generation = self.generation + 1
  self.running = true
  self.attempt = 0
  self.reason = reason
  self:_attempt(self.generation)
  return true
end

function Controller:is_running()
  return self.running
end

function M.new(options)
  local seed = parse_tmux_seed(options.tmux, options.pane)
  return setmetatable({
    seed = seed,
    helper_path = options.helper_path,
    decode = options.decode,
    run = options.run or default_run,
    defer = options.defer or default_defer,
    handshake = options.handshake,
    commit = options.commit,
    candidate_disposition = options.candidate_disposition,
    on_candidate = options.on_candidate,
    on_stop = options.on_stop,
    generation = 0,
    running = false,
    attempt = 0,
    timer = nil,
    process = nil,
    handshake_handle = nil,
    candidate = nil,
  }, Controller)
end

return M
