local M = {}
local uv = vim.uv or vim.loop
local state = { commands = {}, sequence = 0 }
local operator = "v:lua.require'ibudo.comments'.operator"

local function report(message)
  vim.notify("Ibudo: " .. message, vim.log.levels.ERROR)
end

-- Read only enough complete UTF-8 scalars to let the model detect truncation.
local function source_text(buffer, first, last)
  local chunks, size = {}, 0
  for line = first, last do
    local text = vim.api.nvim_buf_get_lines(buffer, line - 1, line, false)[1]
    if line > first then text = "\n" .. text end
    if size + #text > 65536 then
      local stop = 65537 - size
      while stop < #text and text:byte(stop + 1) >= 128 and text:byte(stop + 1) < 192 do
        stop = stop + 1
      end
      chunks[#chunks + 1] = text:sub(1, stop)
      break
    end
    chunks[#chunks + 1], size = text, size + #text
  end
  return table.concat(chunks)
end

local function send(submission)
  -- Save before sending: a timeout or disconnect may follow a successful append.
  state.failed = submission
  submission.transport(vim.deepcopy(submission.payload), function(ok, message)
    if ok then
      if state.failed == submission then state.failed = nil end
    else
      report((message or "comment request failed") .. "; use :IbudoCommentRetry to retry.")
    end
  end)
end

function M.comment(first, last)
  local buffer = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(buffer)
  if path == "" or vim.bo[buffer].buftype ~= "" or path:find("%z") then
    report("comments require a named file buffer.")
    return
  end
  first, last = math.min(first, last), math.max(first, last)
  local transport, message = state.capture()
  if not transport then report(message or "comment transport unavailable."); return end
  state.sequence = state.sequence + 1
  local submission = {
    transport = transport,
    payload = {
      comment_id = "nvim-comment-" .. tostring(uv.os_getpid()) .. "-" .. ("%.0f"):format(uv.hrtime()) .. "-" .. state.sequence,
      path = path, start_line = first, end_line = last,
      selected_text = source_text(buffer, first, last),
    },
  }
  vim.ui.input({ prompt = "Ibudo comment: " }, function(text)
    if not text or not text:find("%S") then return end
    submission.payload.comment_text = text
    if #text > 8192 then
      state.failed = submission
      report("comment exceeds 8192 UTF-8 bytes; use :IbudoCommentRetry to edit.")
      return
    end
    send(submission)
  end)
end

function M.operator()
  M.comment(vim.fn.line("'["), vim.fn.line("']"))
end

function M.retry()
  local submission = state.failed
  if not submission then report("no failed comment to retry."); return end
  if #submission.payload.comment_text > 8192 then
    vim.ui.input({ prompt = "Ibudo comment: ", default = submission.payload.comment_text }, function(text)
      if not text or not text:find("%S") then return end
      if #text > 8192 then report("comment exceeds 8192 UTF-8 bytes."); return end
      submission.payload.comment_text = text
      send(submission)
    end)
  else
    send(submission)
  end
end

function M.comment_operator()
  vim.go.operatorfunc = operator
  return "g@"
end

function M.comment_line()
  return M.comment_operator() .. "_"
end

local function command(name, callback, opts)
  if vim.fn.exists(":" .. name) ~= 0 then return end
  vim.api.nvim_create_user_command(name, callback, opts)
  state.commands[name] = vim.api.nvim_get_commands({})[name].definition
end

function M.setup(opts)
  opts = opts or {}
  state.capture = opts.capture or function() return nil, "comment transport unavailable." end
  if state.loaded then return end
  state.loaded = true
  state.previous_operator = vim.go.operatorfunc
  command("IbudoComment", function(cmd) M.comment(cmd.line1, cmd.line2) end, { range = true })
  command("IbudoCommentRetry", M.retry, {})
end

function M.unload()
  for name, definition in pairs(state.commands) do
    local current = vim.api.nvim_get_commands({})[name]
    if current and current.definition == definition then vim.api.nvim_del_user_command(name) end
  end
  if vim.go.operatorfunc == operator then vim.go.operatorfunc = state.previous_operator end
  state.commands, state.loaded = {}, false
end

return M
