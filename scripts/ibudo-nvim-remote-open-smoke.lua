local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root .. '/Ibudo/tool-integrations/ibudo.nvim')
local directory = assert(vim.env.IBUDO_OPEN_SMOKE_DIR)
vim.fn.mkdir(directory, 'p')
local helper, requests = directory .. '/helper', directory .. '/requests'
vim.fn.writefile({}, requests)
vim.env.IBUDO_OPEN_SMOKE_REQUESTS = requests
vim.env.IBUDO_SOCKET_PATH = directory .. '/absent-app.sock'
vim.env.TMUX, vim.env.TMUX_PANE = nil, nil
if vim.env.IBUDO_OPEN_SMOKE_DUAL == '1' then
  vim.env.IBUDO_REMOTE_TOOL_HELPER = nil
  vim.env.IBUDO_REMOTE_TOOL_DUAL_HELPER = helper
  vim.env.IBUDO_REMOTE_TOOL_OPEN = '1'
else
  vim.env.IBUDO_REMOTE_TOOL_HELPER = helper
  vim.env.IBUDO_REMOTE_TOOL_DUAL_HELPER = nil
end
vim.fn.writefile({
  '#!/bin/sh',
  'payload=$(cat)',
  'printf "%s\\n" "$payload" >> "$IBUDO_OPEN_SMOKE_REQUESTS"',
  'case "$payload" in',
  '*tool.nvim.open_in_ibudo*)',
  '  case "$payload" in *no-app.txt*) echo "no Ibudo app is showing this tab" >&2; exit 1 ;; esac',
  [[  printf '%s\n' '{"status":"ok"}' ;;]],
  [[*) printf '%s\n' '{"address":{"remoteCapabilitySessionID":"s","paneContentID":"p","connectionGeneration":"g","toolKind":"nvim","toolInstanceID":"test","toolGeneration":1},"registrationID":"registration","registrationGeneration":1,"capabilityID":"capability"}' ;;]],
  'esac',
}, helper)
assert(vim.uv.fs_chmod(helper, 448))

local function read_open_requests()
  local opens, registered_paths = {}, {}
  for _, line in ipairs(vim.fn.readfile(requests)) do
    local request = vim.json.decode(line)
    if request.buffers then
      registered_paths = request.buffers
    elseif request.method == 'tool.nvim.open_in_ibudo' then
      assert(vim.tbl_contains(registered_paths, request.absoluteRemotePath))
      opens[#opens + 1] = request
    end
  end
  return opens
end

local function run()
  local plugin = require('ibudo')
  local current = directory .. '/current.txt'
  vim.cmd.file(vim.fn.fnameescape(current))
  plugin.setup()
  for _, command in ipairs({ 'IbudoOpenCurrent', 'IbudoOpenPath', 'IbudoOpenUnderCursor', 'IbudoOpenSelection' }) do
    assert(vim.fn.exists(':' .. command) == 2, command .. ' not registered')
  end
  vim.cmd.IbudoOpenCurrent()
  assert(vim.wait(3000, function() return #read_open_requests() == 1 end, 10))
  local error_message
  vim.api.nvim_err_writeln = function(message) error_message = message end
  local explicit = directory .. '/no-app.txt'
  vim.cmd.IbudoOpenPath(vim.fn.fnameescape(explicit))
  assert(vim.wait(3000, function() return error_message ~= nil end, 10), "Neovim did not report the no-app error")
  local opens = read_open_requests()
  assert(#opens == 2 and opens[1].absoluteRemotePath == current and opens[2].absoluteRemotePath == explicit)
  assert(opens[1].registrationID == 'registration' and opens[2].sequence > opens[1].sequence)
  assert(error_message:find('no Ibudo app is showing this tab', 1, true), error_message)
  assert(vim.api.nvim_buf_get_name(0) == current, 'helper request changed the Neovim buffer')
  plugin.unload()
end

local ok, err = pcall(run)
if not ok then
  io.stderr:write(tostring(err) .. '\n')
  vim.cmd.cquit()
end
print('ibudo nvim remote open smoke passed')
