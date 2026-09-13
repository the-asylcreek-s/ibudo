local uv = vim.uv or vim.loop
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
package.path = root
  .. "/Ibudo/tool-integrations/ibudo.nvim/lua/?.lua;"
  .. root
  .. "/Ibudo/tool-integrations/ibudo.nvim/lua/?/init.lua;"
  .. package.path

local directory = vim.fn.tempname()
vim.fn.mkdir(directory .. "/.ibudo", "p")
directory = uv.fs_realpath(directory)
vim.env.HOME = directory
local helper = directory .. "/test helper"
local requests = directory .. "/requests"
local stale_helper = directory .. "/stale helper"
local stale_calls = directory .. "/stale-calls"
vim.fn.writefile({
  "#!/bin/sh",
  'printf "%s\\n" "$1" >> "$IBUDO_NVIM_REMOTE_TEST_STALE_CALLS"',
  "exit 2",
}, stale_helper)
uv.fs_chmod(stale_helper, 448)
vim.env.IBUDO_NVIM_REMOTE_TEST_STALE_CALLS = stale_calls
vim.fn.writefile({
  "#!/bin/sh",
  '[ "$1" != internal-tool-route ] || exit "${IBUDO_NVIM_REMOTE_TEST_ROUTE:-0}"',
  '[ "$1" = internal-tool-report ] || exit 1',
  'cat >> "$IBUDO_NVIM_REMOTE_TEST_REQUESTS"',
  'printf "\\n" >> "$IBUDO_NVIM_REMOTE_TEST_REQUESTS"',
  "sleep 0.05",
  '[ "${IBUDO_NVIM_REMOTE_TEST_ROUTE:-0}" != 2 ] || exit 1',
  [[printf '%s\n' '{"address":{"toolKind":"nvim","toolInstanceID":"test","toolGeneration":1},"registrationID":"registration","registrationGeneration":1,"capabilityID":"capability"}']],
}, helper)
uv.fs_chmod(helper, 448)
uv.fs_symlink(helper, directory .. "/.ibudo/tool-helper")
vim.env.IBUDO_NVIM_REMOTE_TEST_REQUESTS = requests

local function reports()
  if vim.fn.filereadable(requests) == 0 then
    return {}
  end
  local result = {}
  for _, line in ipairs(vim.fn.readfile(requests)) do
    if line ~= "" then
      result[#result + 1] = vim.json.decode(line)
    end
  end
  return result
end

local function wait_report(count)
  assert(
    vim.wait(2000, function()
      return #reports() >= count
    end, 10),
    "canonical plugin did not report remote context"
  )
  vim.wait(100, function()
    return false
  end, 10)
  return reports()[count]
end

local function run()
  local plugin = require("ibudo")
  local remote = require("ibudo.remote")
  vim.env.IBUDO_REMOTE_TOOL_HELPER = helper
  vim.env.IBUDO_REMOTE_TOOL_CHANNEL = "test-channel"
  vim.env.IBUDO_REMOTE_TOOL_RUNTIME = nil
  vim.env.TMUX = nil
  vim.env.TMUX_PANE = nil
  vim.env.IBUDO_SOCKET_PATH = directory .. "/stale-local-socket"
  assert(remote.helper() == helper, "direct nvim ignored its explicit helper")
  local root_buffer = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(root_buffer, "/")
  vim.bo[root_buffer].buftype = ""
  vim.cmd.edit(vim.fn.fnameescape(directory .. "/direct.txt"))
  plugin.setup()
  local registered = wait_report(1)
  assert(registered.method == "tool.register", "direct nvim did not register")
  assert(registered.currentFile == directory .. "/direct.txt", "current file missing")
  assert(
    #registered.buffers == 1 and registered.buffers[1] == registered.currentFile,
    "hidden root buffer contaminated remote file context"
  )
  assert(registered.rpcPath and registered.rpcPath ~= "", "nvim RPC endpoint missing")
  assert(registered.processID == vim.fn.getpid(), "process ownership missing")
  vim.api.nvim_exec_autocmds("DirChanged", {})
  local updated = wait_report(2)
  assert(updated.method == "tool.context.update", "registration was not reused: " .. vim.inspect(updated))
  assert(updated.registrationID == "registration" and updated.sequence == 1, "update authority missing")
  vim.api.nvim_exec_autocmds("DirChanged", {})
  plugin.unload()
  vim.api.nvim_exec_autocmds("DirChanged", {})
  vim.wait(100, function()
    return false
  end, 10)
  local unloaded = reports()
  assert(#unloaded == 4 and unloaded[4].method == "tool.unregister", "unload did not unregister")
  assert(
    unloaded[4].registrationID == "registration" and unloaded[4].sequence == 3,
    "unregister did not carry the last registration authority"
  )

  vim.env.HOME = directory
  vim.env.IBUDO_REMOTE_TOOL_HELPER = stale_helper
  vim.env.IBUDO_REMOTE_TOOL_CHANNEL = nil
  vim.env.TMUX = "/test/tmux,1,0"
  vim.env.TMUX_PANE = "%7"
  vim.env.IBUDO_NVIM_REMOTE_TEST_ROUTE = "0"
  assert(remote.helper() == directory .. "/.ibudo/tool-helper", "nested nvim helper discovery failed")
  plugin.setup()
  local nested = wait_report(5)
  assert(vim.fn.filereadable(stale_calls) == 0, "nested nvim used inherited stale helper")
  assert(nested.method == "tool.register" and nested.tmuxPaneID == "%7", "nested pane discovery input missing")
  assert(nested.address.toolInstanceID ~= registered.address.toolInstanceID, "reload reused stopped instance")
  plugin.unload()
  local registrations = 0
  for _, request in ipairs(reports()) do
    if request.method == "tool.register" then
      registrations = registrations + 1
      assert(registrations == 1, "reload retained an earlier registration")
    elseif request.method == "tool.unregister" then
      registrations = registrations - 1
    end
  end
  assert(registrations == 0, "unload retained a remote registration")

  vim.env.IBUDO_NVIM_REMOTE_TEST_ROUTE = "2"
  plugin.setup()
  wait_report(7)
  assert(vim.fn.exists(":IbudoOpenCurrent") == 0, "ambiguous remote owner fell back to local lifecycle")
  plugin.unload()

  vim.env.IBUDO_NVIM_REMOTE_TEST_ROUTE = "4"
  assert(remote.helper() == nil, "local tmux incorrectly selected remote helper")
  local before_local = #reports()
  plugin.setup()
  assert(vim.fn.exists(":IbudoOpenCurrent") == 2, "local tmux did not select the local lifecycle")
  plugin.unload()
  assert(#reports() == before_local, "local tmux sent remote lifecycle reports")

  uv.fs_unlink(directory .. "/.ibudo/tool-helper")
  vim.env.IBUDO_REMOTE_TOOL_HELPER = helper
  vim.env.IBUDO_NVIM_REMOTE_TEST_ROUTE = "0"
  assert(remote.helper() == helper, "nested nvim lost explicit helper fallback")
end

local ok, failure = xpcall(run, debug.traceback)
pcall(require("ibudo").unload)
vim.fn.delete(directory, "rf")
if not ok then
  print(failure)
  vim.cmd.cquit()
end
print("canonical nvim remote smoke passed")
