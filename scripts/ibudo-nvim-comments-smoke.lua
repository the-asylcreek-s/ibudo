local uv = vim.uv or vim.loop
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
package.path = root .. "/Ibudo/tool-integrations/ibudo.nvim/lua/?.lua;" .. root .. "/Ibudo/tool-integrations/ibudo.nvim/lua/?/init.lua;" .. package.path
local function eq(a, b) assert(vim.deep_equal(a, b), vim.inspect(a) .. " != " .. vim.inspect(b)) end
local socket = vim.fn.tempname() .. ".sock"
local server, received, reject = uv.new_pipe(false), {}, false
local generation, context_requests = 1, 0
server:bind(socket)
server:listen(8, function()
  local client, chunks = uv.new_pipe(false), {}
  server:accept(client)
  client:read_start(function(err, data)
    assert(not err)
    if data then chunks[#chunks + 1] = data; return end
    local request = vim.json.decode(table.concat(chunks))
    local response = { ok = true, data = { context_generation = generation } }
    if request.intent.kind == "context.current" then context_requests = context_requests + 1 end
    if request.intent.action_id == "tool.nvim.add_comment" then
      received[#received + 1] = request
      if reject then response = { ok = false, error = { detail = "test rejection" } } end
    end
    client:write(reject == "malformed" and request.intent.action_id == "tool.nvim.add_comment" and "{" or vim.json.encode(response))
    client:shutdown(function() client:close() end)
  end)
end)
vim.env.IBUDO_SOCKET_PATH = socket
vim.env.IBUDO_APP_BOOT_ID = "boot-1"
vim.env.IBUDO_WORKSPACE_ID = "workspace-1"
vim.env.IBUDO_WORKSPACE_TAB_ID = "tab-1"
vim.env.IBUDO_PANE_ID = "pane-1"
vim.env.IBUDO_REMOTE_HELPER = nil
vim.g.mapleader = " "
local errors = {}
vim.notify = function(message) errors[#errors + 1] = message end
local reply, pending = "comment", nil
vim.ui.input = function(_, callback)
  if reply == "ASYNC" then pending = callback else callback(reply) end
end
vim.cmd("file /tmp/ibudo-comment-source.swift")
local source = vim.api.nvim_get_current_buf()
local source_path = vim.api.nvim_buf_get_name(source)
local lines = { "one", "two", "three", "", "five", "six", "seven", "eight" }
vim.api.nvim_buf_set_lines(source, 0, -1, false, lines)
vim.fn.setreg('"', "unchanged")
local ibudo = require("ibudo")
local before_setup = { vim.api.nvim_get_keymap("n"), vim.api.nvim_get_keymap("x") }
ibudo.setup()
eq({ vim.api.nvim_get_keymap("n"), vim.api.nvim_get_keymap("x") }, before_setup)
vim.keymap.set({ "n", "x" }, "<leader>ic", ibudo.comment_operator, { expr = true })
vim.keymap.set("n", "<leader>icc", ibudo.comment_line, { expr = true })
assert(vim.wait(1500, function() return vim.fn.exists(":IbudoComment") == 2 end))
vim.wait(200)
local function keys(value)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(value, true, false, true), "xt", false)
  vim.wait(30)
end
local function check(value, first, last)
  local count = #received
  keys(value)
  assert(vim.wait(1000, function() return #received == count + 1 end), "missing comment for " .. value)
  eq(received[#received].intent.payload.start_line, first)
  eq(received[#received].intent.payload.end_line, last)
end
generation = 2
local previous_context_requests = context_requests
check("gg icc", 1, 1)
eq(received[#received].address.context_generation, nil)
eq(context_requests, previous_context_requests)
eq(#errors, 0)
check("gg3 icc", 1, 3)
check("gg ic2j", 1, 3)
check("5G icgg", 1, 5)
check("5G icG", 5, 8)
check("gg icip", 1, 3)
check("ggV2j ic", 1, 3)
check("3GV2k ic", 1, 3)
check("ggv2j ic", 1, 3)
check("gg<C-v>2j ic", 1, 3)
vim.o.selection = "exclusive"
check("ggv2j ic", 1, 2)
vim.o.selection = "inclusive"
check("gg icc", 1, 1)
local originalID = received[#received].intent.payload.comment_id
check("j.", 2, 2)
assert(received[#received].intent.payload.comment_id ~= originalID)
keys(":2,3IbudoComment<CR>")
eq(received[#received].intent.payload.start_line, 2)
eq(received[#received].intent.payload.end_line, 3)
local count = #received
reply = nil; keys("gg icc")
reply = "  "; keys("gg icc")
eq(#received, count)
reply = "ASYNC"; keys("gg ic2j")
assert(pending)
vim.cmd("enew!")
vim.cmd("file /tmp/other.swift")
vim.env.IBUDO_PANE_ID = "different-pane"
vim.api.nvim_buf_set_lines(source, 0, 1, false, { "edited after capture" })
generation = generation + 1
pending("async comment")
assert(vim.wait(1000, function() return #received == count + 1 end))
local snapshot = received[#received]
eq(snapshot.intent.payload.path, source_path)
eq(snapshot.intent.payload.selected_text, "one\ntwo\nthree")
eq(snapshot.address.origin_pane, "pane:pane-1")
vim.api.nvim_set_current_buf(source)
vim.api.nvim_buf_set_lines(source, 0, -1, false, lines)
reply = "retry text"; reject = true
check("gg icc", 1, 1)
vim.wait(50)
local failed = vim.deepcopy(received[#received])
assert(#errors > 0)
reject = false
keys(":IbudoCommentRetry<CR>")
assert(vim.wait(1000, function() return #received == count + 3 end))
eq(received[#received], failed)
local uncertain_count = #received
reject = "malformed"
check("gg icc", 1, 1)
local uncertain = vim.deepcopy(received[#received])
vim.wait(100)
eq(#received, uncertain_count + 1)
reject = false
keys(":IbudoCommentRetry<CR>")
assert(vim.wait(1000, function() return #received == uncertain_count + 2 end))
eq(received[#received], uncertain)
eq(vim.api.nvim_buf_get_lines(source, 0, -1, false), lines)
eq(vim.fn.getreg('"'), "unchanged")
vim.api.nvim_buf_set_lines(source, 0, -1, false, { string.rep("a", 65535) .. "😀tail" })
reply = "unicode"; check("gg icc", 1, 1)
eq(#received[#received].intent.payload.selected_text, 65539)
vim.api.nvim_buf_set_lines(source, 0, -1, false, { string.rep("a", 65536), "second" })
check("gg icj", 1, 2)
eq(#received[#received].intent.payload.selected_text, 65537)
eq(received[#received].intent.payload.selected_text:sub(-1), "\n")
local prior = #received
vim.bo.buftype = "nofile"; keys("gg icc"); eq(#received, prior)
vim.bo.buftype = ""
-- Global context changes during a prompt and retry preserve the captured request.
reply = "ASYNC"; keys("gg icc")
local before_revision = #received
local before_revision_errors = #errors
generation = generation + 1
pending("changed generation")
assert(vim.wait(1000, function() return #received == before_revision + 1 end))
eq(received[#received].address.context_generation, nil)
vim.wait(100)
eq(#errors, before_revision_errors)
reject = "malformed"
reply = "retry across revision"; check("gg icc", 1, 1)
local captured = vim.deepcopy(received[#received])
vim.wait(100)
generation = generation + 1
reject = false
keys(":IbudoCommentRetry<CR>")
assert(vim.wait(1000, function() return #received == before_revision + 3 end))
eq(received[#received], captured)
-- Replacing the registration while the prompt is open must not route to its successor.
reply = "ASYNC"; keys("gg icc")
local stale_reply, before_unload = pending, #received
local user_maps = { vim.api.nvim_get_keymap("n"), vim.api.nvim_get_keymap("x") }
ibudo.setup()
eq({ vim.api.nvim_get_keymap("n"), vim.api.nvim_get_keymap("x") }, user_maps)
ibudo.unload()
stale_reply("old owner")
vim.wait(50)
eq(#received, before_unload)
eq({ vim.api.nvim_get_keymap("n"), vim.api.nvim_get_keymap("x") }, user_maps)
ibudo.setup()
eq({ vim.api.nvim_get_keymap("n"), vim.api.nvim_get_keymap("x") }, user_maps)
ibudo.unload()
eq({ vim.api.nvim_get_keymap("n"), vim.api.nvim_get_keymap("x") }, user_maps)
server:close(); uv.fs_unlink(socket)
print("ibudo nvim comments smoke passed")
vim.cmd("qa!")
