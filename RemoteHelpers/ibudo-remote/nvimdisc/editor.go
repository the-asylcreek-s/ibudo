package nvimdisc

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-remote/internal/remotetool"
	"ibudo-remote/nvimrpc"
)

const (
	dialTimeout   = 2 * time.Second
	setupTimeout  = 2 * time.Second
	pullTimeout   = time.Second
	changedMethod = "ibudo.changed"
	maxBuffers    = 16
)

// installLua tells us about changes. The group is named after our channel, so two Ibudo panes
// following one editor (two tmux clients on one session) each keep their own, and a reattach on
// the same channel replaces its own. When the channel is gone the autocommand removes its group,
// so the user never sees an error from it, and hands vim.g.ibudo_channel to another live Ibudo
// channel, listed in _G.__ibudo_channels for the plugin to fall back on too.
const installLua = `local chan = ...
local live = _G.__ibudo_channels or {}
_G.__ibudo_channels = live
live[chan] = true
vim.g.ibudo_channel = chan
local group = vim.api.nvim_create_augroup('ibudo_discovery_' .. chan, { clear = true })
vim.api.nvim_create_autocmd({ 'BufEnter', 'BufAdd', 'BufDelete', 'BufFilePost', 'DirChanged' }, {
  group = group,
  callback = function()
    local ok, sent = pcall(vim.rpcnotify, chan, 'ibudo.changed')
    if not ok or sent == 0 then
      pcall(vim.api.nvim_del_augroup_by_id, group)
      live[chan] = nil
      if vim.g.ibudo_channel == chan then vim.g.ibudo_channel = next(live) end
    end
  end,
})
return true`

// pullLua reads paths only: never buffer text.
const pullLua = `local out = { cwd = vim.fn.getcwd(), bufs = {}, cur = vim.api.nvim_buf_get_name(0) }
if vim.bo.buftype ~= '' then out.cur = '' end
for _, b in ipairs(vim.api.nvim_list_bufs()) do
  if #out.bufs >= 16 then break end
  if vim.bo[b].buflisted and vim.bo[b].buftype == '' then
    local name = vim.api.nvim_buf_get_name(b)
    if name:sub(1, 1) == '/' then table.insert(out.bufs, name) end
  end
end
return out`

// editor is one attached Neovim: its RPC connection and its owned registration.
type editor struct {
	d       *Discoverer
	target  target
	tui     int
	client  *nvimrpc.Client
	regID   atomic.Pointer[string] // set once RegisterOwned returns; requests before that are refused
	changed chan struct{}          // capacity 1: Neovim said something changed, pull again
	stop    chan struct{}

	stopOnce    sync.Once
	releaseOnce sync.Once
}

// shutdown ends the connection and the worker. It is the registration's close function, so it
// must not block or call the Service.
func (e *editor) shutdown() {
	e.stopOnce.Do(func() {
		close(e.stop)
		e.client.Close()
	})
}

func (e *editor) stopped() bool {
	select {
	case <-e.stop:
		return true
	default:
		return false
	}
}

// release detaches: the connection closes and the registration goes. It is safe to repeat.
func (e *editor) release() {
	e.releaseOnce.Do(func() {
		e.shutdown()
		if id := e.regID.Load(); id != nil {
			e.d.s.Unregister(*id)
		}
		e.d.mu.Lock()
		if e.d.cur == e {
			e.d.cur = nil
		}
		e.d.mu.Unlock()
	})
}

// attach connects to the editor t names and registers it, or returns nil.
func (d *Discoverer) attach(t target) *editor {
	serverPID, socket, err := d.sys.server(t.tui.PID)
	if err != nil {
		return nil
	}
	client, err := nvimrpc.Dial(socket, serverPID, dialTimeout)
	if err != nil {
		return nil
	}
	e := &editor{d: d, target: t, tui: t.tui.PID, client: client, changed: make(chan struct{}, 1), stop: make(chan struct{})}
	client.SetOnNotification(func(method string, _ []any) {
		if method == changedMethod {
			e.poke()
		}
	})
	client.SetOnRequest(e.onRequest)
	ctx, cancel := context.WithTimeout(context.Background(), setupTimeout)
	defer cancel()
	request, err := e.setup(ctx)
	if err != nil {
		client.Close()
		return nil
	}
	session, ok := d.s.Session()
	if !ok {
		client.Close()
		return nil
	}
	request.Address = remotetool.Address{SessionAddress: session, ToolKind: "nvim", ToolInstanceID: d.instance, ToolGeneration: d.generation.Add(1)}
	request.RPCPath = socket
	request.ProcessID = serverPID
	request.TmuxPaneID = t.paneID
	reg, err := d.s.RegisterOwned(request, e.shutdown)
	if err != nil {
		client.Close()
		return nil
	}
	e.regID.Store(&reg.RegistrationID)
	go e.run()
	return e
}

// setup names our channel to Neovim, subscribes to changes and reads the first context.
func (e *editor) setup(ctx context.Context) (remotetool.Request, error) {
	id, err := e.client.ChannelID()
	if err != nil {
		return remotetool.Request{}, err
	}
	if _, err := e.client.Call(ctx, "nvim_exec_lua", installLua, []any{id}); err != nil {
		return remotetool.Request{}, err
	}
	return e.pull(ctx)
}

func (e *editor) poke() {
	select {
	case e.changed <- struct{}{}:
	default:
	}
}

// run is the editor's one worker: it pulls when poked and detaches when the connection ends,
// kill -9 included.
func (e *editor) run() {
	defer e.release()
	for {
		select {
		case <-e.stop:
			return
		case <-e.client.Done():
			return
		case <-e.changed:
			ctx, cancel := context.WithTimeout(context.Background(), pullTimeout)
			request, err := e.pull(ctx)
			cancel()
			if err == nil {
				_ = e.d.s.UpdateOwned(*e.regID.Load(), request)
			}
		}
	}
}

// pull reads the editor's context as a request: working directory, current file and up to 16
// buffer names. Anything that is not a clean absolute path is left out.
func (e *editor) pull(ctx context.Context) (remotetool.Request, error) {
	result, err := e.client.Call(ctx, "nvim_exec_lua", pullLua, []any{})
	if err != nil {
		return remotetool.Request{}, err
	}
	return contextRequest(result, e.tui)
}

func contextRequest(result any, tui int) (remotetool.Request, error) {
	fields, ok := result.(map[string]any)
	if !ok {
		return remotetool.Request{}, errors.New("nvimdisc: malformed context")
	}
	usable := func(value any) (string, bool) {
		path, _ := value.(string)
		return path, remotetool.ValidPath(path) && path != "/"
	}
	request := remotetool.Request{ForegroundProcessID: tui, Buffers: []string{}}
	if cwd, _ := fields["cwd"].(string); remotetool.ValidPath(cwd) {
		request.CWD = &cwd
	}
	if current, ok := usable(fields["cur"]); ok {
		request.CurrentFile = &current
	}
	names, _ := fields["bufs"].([]any)
	for _, name := range names {
		if path, ok := usable(name); ok && len(request.Buffers) < maxBuffers {
			request.Buffers = append(request.Buffers, path)
		}
	}
	return request, nil
}
