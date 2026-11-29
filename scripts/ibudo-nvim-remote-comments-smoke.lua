local uv = vim.uv or vim.loop
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.runtimepath:prepend(root .. '/Ibudo/tool-integrations/ibudo.nvim')
local directory = vim.fn.tempname()
vim.fn.mkdir(directory, 'p')
local helper, requests = directory .. '/helper', directory .. '/requests'
if vim.env.IBUDO_COMMENT_SMOKE_DUAL == '1' then
  vim.env.IBUDO_REMOTE_TOOL_HELPER = nil
  vim.env.IBUDO_REMOTE_TOOL_DUAL_HELPER = helper
  vim.env.IBUDO_REMOTE_TOOL_COMMENTS = '1'
  vim.env.IBUDO_SOCKET_PATH = directory .. '/absent-app.sock'
else
  vim.env.IBUDO_REMOTE_TOOL_HELPER = helper
  vim.env.IBUDO_REMOTE_TOOL_DUAL_HELPER = nil
end
vim.env.TMUX, vim.env.TMUX_PANE = nil, nil
vim.env.IBUDO_COMMENT_REQUESTS = requests
vim.fn.writefile({
  '#!/bin/sh',
  'payload=$(cat)',
  'printf "%s\\n" "$payload" >> "$IBUDO_COMMENT_REQUESTS"',
  'case "$payload" in',
  '*tool.nvim.comment*) printf \'%s\\n\' \'{"status":"ok"}\' ;;',
  [[*) printf '%s\n' '{"address":{"remoteCapabilitySessionID":"s","paneContentID":"p","connectionGeneration":"g","toolKind":"nvim","toolInstanceID":"test","toolGeneration":1},"registrationID":"registration","registrationGeneration":1,"capabilityID":"capability"}' ;;]],
  'esac',
}, helper)
uv.fs_chmod(helper, 448)
local function submitted()
  local result = {}
  if vim.fn.filereadable(requests) == 1 then
    for _, line in ipairs(vim.fn.readfile(requests)) do
      local request = vim.json.decode(line)
      if request.method == 'tool.nvim.comment' then result[#result + 1] = request end
    end
  end
  return result
end
local function run()
  local plugin = require('ibudo')
  vim.cmd('file ' .. directory .. '/unsaved.swift')
  vim.api.nvim_buf_set_lines(0, 0, -1, false, {'first unsaved', 'second unsaved', 'third'})
  plugin.setup()
  vim.keymap.set('n', 'ic', plugin.comment_operator, {expr = true})
  vim.keymap.set('n', 'icc', plugin.comment_line, {expr = true})
  vim.ui.input = function(_, callback) callback('remote note') end
  vim.api.nvim_feedkeys('ggic2j', 'xt', false)
  assert(vim.wait(3000, function() return #submitted() == 1 end, 10), 'operator did not submit')
  local first = submitted()[1]
  assert(first.comment.start_line == 1 and first.comment.end_line == 3)
  assert(first.comment.selected_text == 'first unsaved\nsecond unsaved\nthird')
  assert(first.registrationID == 'registration' and first.address.remoteCapabilitySessionID == 's')
  local pending
  vim.ui.input = function(_, callback) pending = callback end
  vim.cmd('IbudoComment')
  plugin.unload()
  pending('stale comment')
  vim.wait(100, function() return false end)
  assert(#submitted() == 1, 'stale capture was submitted')
  assert(vim.fn.maparg('ic', 'n') ~= '', 'plugin deleted user mapping')
end
local ok, err = pcall(run)
require('ibudo').unload()
vim.fn.delete(directory, 'rf')
if not ok then error(err) end
print('ibudo nvim remote comments smoke passed')
