-- Run with nvim --headless -u NONE -i NONE -n -l scripts/verify-keymap-schema.lua <schema> [keymap]
-- Uses a temporary buffer and isolated LSP settings, never the user's editor configuration.
local schema_path = vim.fn.fnamemodify(arg[1] or "Ibudo/schemas/keymap.schema.json", ":p")
local schema = vim.json.decode(table.concat(vim.fn.readfile(schema_path), "\n"))
local server = vim.env.IBUDO_JSON_LANGUAGE_SERVER or vim.fn.exepath("vscode-json-language-server")
if server == "" then
  server = vim.fn.stdpath("data") .. "/mason/bin/vscode-json-language-server"
end
assert(vim.fn.executable(server) == 1, "Install jsonls or set IBUDO_JSON_LANGUAGE_SERVER")

local buffer = vim.api.nvim_get_current_buf()
local filename = vim.fn.getcwd() .. "/.build/keymap-schema-editor/keymap.jsonc"
vim.api.nvim_buf_set_name(buffer, filename)
vim.bo[buffer].filetype = "jsonc"
vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "[]" })
local uri = vim.uri_from_fname(filename)
local capabilities = vim.lsp.protocol.make_client_capabilities()
capabilities.textDocument.completion.completionItem.snippetSupport = true
local id = assert(vim.lsp.start({
  name = "ibudo-keymap-schema-check",
  cmd = { server, "--stdio" },
  root_dir = vim.fn.getcwd(),
  capabilities = capabilities,
  flags = { debounce_text_changes = 0 },
  settings = {
    json = {
      validate = { enable = true },
      schemas = { { fileMatch = { filename }, url = vim.uri_from_fname(schema_path) } },
    },
  },
}))
local client = assert(vim.lsp.get_client_by_id(id))
assert(vim.wait(10000, function() return client.initialized end, 10), "jsonls did not initialize")

local function request(method, params)
  local response, err = client:request_sync(method, params, 10000, buffer)
  assert(response, err)
  assert(not response.err, vim.inspect(response.err))
  return response.result
end

local function set_text(text)
  vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(text, "\n", { plain = true }))
end

local validation_count, completion_count = 0, 0
local function validate(name, text, valid)
  set_text(text)
  local diagnostics = request("json/validate", uri)
  assert((#diagnostics == 0) == valid, name .. ": " .. vim.inspect(diagnostics))
  validation_count = validation_count + 1
end

local function complete(name, marked, expected, exact)
  local offset = assert(marked:find("|", 1, true)) - 1
  set_text(marked:gsub("|", "", 1))
  local response = request("textDocument/completion", {
    textDocument = { uri = uri }, position = { line = 0, character = offset },
  })
  local labels = {}
  for _, item in ipairs(response.items or response) do
    labels[item.label:gsub('^"', ''):gsub('"$', '')] = true
  end
  for _, label in ipairs(expected) do
    assert(labels[label], name .. " missing " .. label .. ": " .. vim.inspect(labels))
  end
  if exact then
    assert(vim.tbl_count(labels) == #expected, name .. " unexpected suggestions: " .. vim.inspect(labels))
  end
  completion_count = completion_count + 1
end

local function group(value, context)
  return '[{"context":"' .. (context or "Workspace") .. '","bindings":{"cmd-r":' .. value .. '}}]'
end

local function wrapper(groups)
  return '{"$schema":' .. vim.json.encode(vim.uri_from_fname(schema_path)) .. ',"keymap":' .. groups .. '}'
end

local ok, failure = xpcall(function()
  local groups = schema.definitions.groups
  local branches = groups.items.properties.bindings.additionalProperties.oneOf
  local all_ids, simple_ids = {}, {}
  for _, choice in ipairs(branches[2].items[1].oneOf) do table.insert(all_ids, choice.const) end
  for _, choice in ipairs(branches[1].oneOf) do table.insert(simple_ids, choice.const) end

  complete("contexts", '[{"context":"|","bindings":{}}]', groups.items.properties.context.enum, true)
  complete("simple actions", group('"|"'), simple_ids, false)
  complete("tuple actions", group('["|",{}]'), all_ids, true)
  complete("empty tuple", group('[|]'), all_ids, true)
  complete("tuple without payload", group('["|"]'), all_ids, true)
  complete("rename fields", group('["pane.rename",{|}]'), { "title", "pane_id", "workspace_tab_id" }, true)
  complete("slot fields", group('["pane.focus_in_slot",{|}]'), { "index", "pane_id", "workspace_tab_id" }, true)
  complete("remote fields", group('["tool.remote.nvim.open",{|}]'),
    { "registration_id", "target_kind", "target_id", "remote_path", "open_mode" }, true)

  validate("empty map", "[]", true)
  validate("comments", "// JSONC\n" .. group('"command_palette.open"'), true)
  validate("disabled", group("null"), true)
  validate("rename in another context", group('["pane.rename",{"title":"Work"}]'), true)
  validate("leader", '[{"context":"TerminalPane","bindings":{"<leader> w c":"command_palette.open"}}]', true)
  validate("leader group name", '[{"context":"Workspace","bindings":{"<leader> p":{"group":"New Pane"}}}]', true)
  validate("empty leader group name", group('{"group":""}'), false)
  validate("unknown leader group field", group('{"group":"Pane","icon":"x"}'), false)
  validate("unknown group fields", '[{"context":"Workspace","extra":true,"bindings":{}}]', true)
  validate("unknown action", group('"missing.action"'), false)
  validate("unknown tuple action", group('["missing.action",{}]'), false)
  validate("ineligible action", group('"diagnostics.reset_session_restore"'), false)
  validate("unknown context", group("null", "Oops"), false)
  validate("missing payload", group('["pane.rename",{}]'), false)
  validate("required payload as string", group('"pane.rename"'), false)
  validate("wrong type", group('["pane.focus_in_slot",{"index":"1"}]'), false)
  validate("unknown payload field", group('["pane.rename",{"title":"Work","index":2}]'), false)
  validate("nested payload", group('["pane.rename",{"title":{}}]'), false)
  validate("extra tuple element", group('["pane.rename",{"title":"Work"},0]'), false)
  validate("empty tuple", group("[]"), false)
  validate("missing tuple payload", group('["command_palette.open"]'), false)
  validate("non-object payload", group('["command_palette.open",null]'), false)
  validate("missing bindings", '[{"context":"Workspace"}]', false)
  validate("wrong root", '{}', false)
  validate("wrapper without schema", '{"keymap":[]}', true)
  validate("wrapper with metadata", '{"keymap":[],"extra":{"nested":true}}', true)
  validate("wrapper without keymap", '{"extra":[]}', false)
  validate("wrong wrapped keymap type", '{"keymap":{}}', false)
  validate("wrong schema type", '{"$schema":42,"keymap":[]}', false)

  -- Exercise every action branch, including actions unavailable in a running app's current context.
  for _, condition in ipairs(branches[2].allOf) do
    local action_id = condition["if"].items[1].const
    local payload_schema = condition["then"].items[2]
    local payload = vim.empty_dict()
    for _, key in ipairs(payload_schema.required) do
      local kind = payload_schema.properties[key].type
      local values = { string = "example", number = 1, boolean = true, null = vim.NIL }
      payload[key] = assert(values[kind])
    end
    validate(action_id, group(vim.json.encode({ action_id, payload })), true)
  end

  local hover_text = group('"command_palette.open"')
  set_text(hover_text)
  local hover = request("textDocument/hover", {
    textDocument = { uri = uri },
    position = { line = 0, character = assert(hover_text:find("command_palette", 1, true)) },
  })
  assert(vim.inspect(hover):find("Open Command Palette", 1, true), "Missing action title hover")

  -- Prove that the in-file $schema works without any editor-specific association.
  client.settings.json.schemas = {}
  client:notify("workspace/didChangeConfiguration", { settings = client.settings })
  validate("unassociated array has no schema", group('"missing.action"'), true)
  complete("automatic context discovery", wrapper('[{"context":"|","bindings":{}}]'),
    groups.items.properties.context.enum, true)
  complete("automatic simple actions", wrapper(group('"|"')), simple_ids, false)
  complete("automatic tuple actions", wrapper(group('["|",{}]')), all_ids, true)
  complete("automatic empty tuple", wrapper(group('[|]')), all_ids, true)
  complete("automatic payload fields", wrapper(group('["pane.rename",{|}]')),
    { "title", "pane_id", "workspace_tab_id" }, true)
  validate("automatic valid wrapper", wrapper(group('["pane.rename",{"title":"Work"}]')), true)
  validate("automatic empty map", wrapper('[]'), true)
  validate("automatic unknown action", wrapper(group('"missing.action"')), false)
  validate("automatic missing payload", wrapper(group('["pane.rename",{}]')), false)
  validate("automatic malformed groups", wrapper('{}'), false)
  if arg[2] then
    local defaults_text = table.concat(vim.fn.readfile(arg[2]), "\n")
    local defaults = vim.json.decode(defaults_text)
    assert(defaults["$schema"] == vim.uri_from_fname(schema_path), "Defaults must reference the tested bundle schema")
    validate("generated defaults", defaults_text, true)
    defaults.keymap[1].bindings["cmd-p"] = "missing.action"
    validate("generated defaults discover schema", vim.json.encode(defaults), false)
  end
  print(string.format("PASS: %d validations, %d completion checks (%d actions), action hover; schema %s",
    validation_count, completion_count, #all_ids, schema_path))
end, debug.traceback)

client:stop(true)
if not ok then
  io.stderr:write(failure .. "\n")
  vim.cmd("cquit 1")
end
vim.cmd("qa!")
