-- Ibudo finds this Neovim by itself and opens the channel in vim.g.ibudo_channel; no setup is needed
-- for that. This plugin only adds the commands that ask Ibudo to act.
local M = {}
local uv = vim.uv or vim.loop
local count, failed = 0, nil

local function fail(message)
  vim.notify("ibùdó: " .. message, vim.log.levels.ERROR)
end

-- Returns true, or false and Ibudo's error code. A live Ibudo channel replaces one that closed.
local function request(method, payload)
  local live = function(c) return c and vim.api.nvim_get_chan_info(c).id ~= nil end
  local chan = vim.g.ibudo_channel
  if not live(chan) then chan = nil; for c in pairs(_G.__ibudo_channels or {}) do if live(c) then chan = c; break end end end
  vim.g.ibudo_channel = chan
  if not chan then return false, "ibùdó is not attached to this Neovim" end
  local ok, err = pcall(vim.rpcrequest, chan, method, payload)
  return ok, not ok and tostring(err) or nil
end

local function send(payload)
  failed = payload -- kept until accepted; resending keeps the id, so a lost reply cannot duplicate
  local ok, message = request("ibudo.comment", payload)
  if ok then failed = nil else fail(message .. "; use :IbudoCommentRetry to retry.") end
end

local function prompt(payload)
  vim.ui.input({ prompt = "ibùdó comment: ", default = payload.comment_text }, function(text)
    if not text or not text:find("%S") then return end
    payload.comment_text = text
    if #text <= 8192 then return send(payload) end
    failed = payload
    fail("comment exceeds 8192 UTF-8 bytes; use :IbudoCommentRetry to edit.")
  end)
end

-- One byte past Ibudo's 65536 limit lets it see the truncation; finish the UTF-8 character.
local function source_text(buf, first, last)
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, first - 1, last, false), "\n")
  local stop = 65537
  while #text > stop and text:byte(stop + 1) >= 128 and text:byte(stop + 1) < 192 do stop = stop + 1 end
  return text:sub(1, stop)
end

function M.comment(first, last)
  local buf = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(buf)
  if path == "" or vim.bo[buf].buftype ~= "" then return fail("comments require a named file buffer.") end
  first, last = math.min(first, last), math.max(first, last)
  count = count + 1
  prompt({
    comment_id = ("nvim-comment-%d-%.0f-%d"):format(uv.os_getpid(), uv.hrtime(), count),
    path = path, start_line = first, end_line = last, selected_text = source_text(buf, first, last),
  })
end

function M.retry()
  if not failed then return fail("no failed comment to retry.") end
  if #failed.comment_text > 8192 then prompt(failed) else send(failed) end
end

function M.operator() M.comment(vim.fn.line("'["), vim.fn.line("']")) end
function M.comment_operator() vim.go.operatorfunc = "v:lua.require'ibudo'.operator"; return "g@" end
function M.comment_line() return M.comment_operator() .. "_" end

-- Falls back to :edit on any error, including a path the editor has not loaded.
local function open(path)
  if not path or path == "" then path = vim.api.nvim_buf_get_name(0) end
  if path == "" then return fail("no file path to open.") end
  path = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(path), ":p"))
  local ok, message = request("ibudo.open_in_ibudo", path)
  if not ok then
    vim.cmd.edit(vim.fn.fnameescape(path))
    fail(message)
  end
end

function M.open_selection()
  local a, b = vim.fn.getpos("'<"), vim.fn.getpos("'>")
  local lines = a[2] > 0 and vim.fn.getline(a[2], b[2]) or {}
  if #lines > 0 then
    lines[#lines] = lines[#lines]:sub(1, b[3])
    lines[1] = lines[1]:sub(a[3])
  end
  open((table.concat(lines, "\n"):match("^%s*(.-)%s*$")))
end

function M.setup()
  local command = vim.api.nvim_create_user_command
  command("IbudoComment", function(c) M.comment(c.line1, c.line2) end, { range = true })
  command("IbudoCommentRetry", M.retry, {})
  command("IbudoOpenCurrent", function() open() end, {})
  command("IbudoOpenPath", function(c) open(c.args) end, { nargs = 1, complete = "file" })
  command("IbudoOpenUnderCursor", function() open(vim.fn.expand("<cfile>")) end, {})
  command("IbudoOpenSelection", M.open_selection, { range = true })
end

return M
