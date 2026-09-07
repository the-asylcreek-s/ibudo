local M = {}
function M.setup()
  local helper, channel = vim.env.IBUDO_REMOTE_TOOL_HELPER, vim.env.IBUDO_REMOTE_TOOL_CHANNEL
  if not channel or channel == '' then channel = vim.env.IBUDO_REMOTE_TOOL_CHANNEL_FILE end
  if not helper or not channel or vim.g.ibudo_remote_tool_started then return end
  vim.g.ibudo_remote_tool_started = true
  local server = vim.v.servername
  if server == '' then server = vim.fn.serverstart() end
  local generation, registration, sequence, pending = 1, nil, 0, false
  local instance = tostring(vim.fn.getpid()) .. '-' .. tostring(vim.uv.hrtime())
  local function path(p) return type(p) == 'string' and p:sub(1,1) == '/' and not p:find('[\r\n]') end
  local function foreground_process()
    local candidate
    for _, ui in ipairs(vim.api.nvim_list_uis()) do
      local info = vim.api.nvim_get_chan_info(ui.chan)
      local client = info.client
      if ui.stdin_tty and ui.stdout_tty and info.stream == 'stdio' and client and client.name == 'nvim-tui' and client.type == 'ui' then
        local pid = client.attributes and client.attributes.pid
        if type(pid) == 'number' and pid > 0 then
          if candidate then return 0 end
          candidate = pid
        end
      end
    end
    return candidate or 0
  end
  local function report()
    if pending then return end
    local buffers = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      local name = vim.api.nvim_buf_get_name(b)
      if #buffers < 16 and vim.bo[b].buftype == '' and path(name) then table.insert(buffers,name) end
    end
    local current = vim.api.nvim_buf_get_name(0)
    if vim.bo.buftype ~= '' or not path(current) then current = nil end
    local request = {method='tool.register',address={toolKind='nvim',toolInstanceID=instance,toolGeneration=generation},rpcPath=server,processID=vim.fn.getpid(),foregroundProcessID=foreground_process(),tmuxPaneID=vim.env.TMUX_PANE,cwd=vim.fn.getcwd(),buffers=buffers,currentFile=current}
    if registration then
      sequence = sequence + 1
      request.method, request.rpcPath = 'tool.context.update', nil
      request.processID, request.tmuxPaneID = nil, nil
      request.address, request.registrationID = registration.address, registration.registrationID
      request.registrationGeneration, request.capabilityID = registration.registrationGeneration, registration.capabilityID
      request.sequence = sequence
    end
    pending = true
    local output = {}
    local job = vim.fn.jobstart({helper,'internal-tool-report'}, {stdout_buffered=true,on_stdout=function(_,lines) output=lines end,on_exit=function(_,code)
      vim.schedule(function()
        pending=false
        if code ~= 0 then registration=nil; generation=generation+1; sequence=0; return end
        if not registration then
          local ok,value=pcall(vim.json.decode,table.concat(output,'\n'))
          if ok and value.registrationID then registration=value else generation=generation+1 end
        end
      end)
    end})
    if job <= 0 then pending=false; return end
    vim.fn.chansend(job,vim.json.encode(request));vim.fn.chanclose(job,'stdin')
  end
  local timer=vim.uv.new_timer()
  timer:start(0,5000,vim.schedule_wrap(report))
  vim.api.nvim_create_autocmd({'DirChanged','BufEnter','BufFilePost'}, {callback=report})
  vim.api.nvim_create_autocmd('VimLeavePre',{once=true,callback=function() timer:stop();timer:close() end})
end
return M
