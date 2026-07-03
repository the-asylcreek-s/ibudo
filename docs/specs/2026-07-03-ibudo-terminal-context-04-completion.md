# Ibudo Terminal Context 04 Completion Evidence

Date: 2026-07-03

Task: `terminal-context.04` nvim Trusted Context And File Routing

Design: `docs/specs/2026-07-03-ibudo-terminal-context-04-design.md`

Plan: `docs/plans/2026-07-03-ibudo-terminal-context-04.md`

## Completed Scope

- Added nvim provider contracts for instance identity, current file, bounded buffers, RPC address, open-file capabilities, last-seen time, and stale deadline.
- Added pure trusted local path policy for nvim cwd, workspace roots, current file, and bounded buffers.
- Added local-control nvim endpoint intents for register, update, heartbeat, and unregister.
- Added allowlisted nvim actions for opening a trusted local file in nvim and opening a trusted nvim path in an Ibudo preview pane.
- Added provider-store freshness handling, heartbeat revival, instance replacement, unregister behavior, and resolver fallback from stale nvim state to lower-precedence cwd sources.
- Wired runtime endpoint handling for nvim lifecycle requests with source, boot, pane, instance, context-generation, SSH, and trusted-path validation.
- Added app-to-nvim RPC through the registered RPC address only, with stable timeout, unavailable, rejected, stale, invalid, and unsupported-capability failures.
- Routed nvim-to-Ibudo file preview requests through `file_preview.open`, including existing-preview focus behavior and non-mutation on rejected requests.
- Added bounded runtime traces for required nvim lifecycle and file-routing events without raw payloads, file contents, selected text, command output, or credentials.
- Bundled a manually loadable `ibudo.nvim` resource under `Ibudo/tool-integrations`, excluded it from Swift compilation, and included it as an app resource for `Ibudo` and `IbudoDebug`.
- Added stale `context_generation` recovery in `ibudo.nvim`: lifecycle and nvim-to-Ibudo action requests refresh `context.current` and retry once before fallback.
- Made `ibudo.nvim` return local-control socket completions to the main nvim loop before invoking callbacks that read editor state.
- Made `ibudo.nvim` send empty heartbeat and unregister payloads as JSON objects, and limited native nvim edit fallback to endpoint-unavailable or rejected requests with resolved local paths.

## Implemented Files

- `IbudoCore/TerminalContext/ResolvedTerminalContextContracts.swift`
- `IbudoCore/TerminalContext/NvimTrustedFilePolicy.swift`
- `IbudoPaneRuntime/TerminalContext/TerminalContextProviderStore.swift`
- `IbudoPaneRuntime/TerminalContext/TerminalContextResolver.swift`
- `IbudoCommands/LocalControl/LocalControlEnvelope.swift`
- `IbudoCommands/LocalControl/LocalControlAllowlist.swift`
- `IbudoCommands/LocalControl/LocalControlErrors.swift`
- `IbudoCommands/Nvim/NvimActionHandlers.swift`
- `IbudoCommands/BuiltInActions.swift`
- `IbudoCommands/FilePreview/FilePreviewActionHandlers.swift`
- `Ibudo/LocalControl/LocalControlEndpoint.swift`
- `Ibudo/LocalControl/LocalControlSocketServer.swift`
- `Ibudo/LocalControl/LocalControlTargetResolver.swift`
- `Ibudo/Nvim/NvimRPCClient.swift`
- `Ibudo/Nvim/NvimRuntimeTraceRecorder.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/TerminalContext/TerminalContextTraceRecorder.swift`
- `Ibudo/tool-integrations/ibudo.nvim/plugin/ibudo.lua`
- `Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua`
- `project.yml`
- Focused SwiftPM and component tests under `SwiftPMTests/` and `IbudoTests/`.

## Verification Commands

Core contracts and trusted path policy:

```sh
swift test --filter IbudoCoreSwiftPMTests
```

Result: passed; 104 tests.

Pane-runtime provider freshness and resolver fallback:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests
```

Result: passed; 151 tests.

Command protocol, allowlist, and nvim actions:

```sh
swift test --filter IbudoCommandsSwiftPMTests
```

Result: passed; 279 tests.

Diagnostics contracts:

```sh
swift test --filter IbudoDiagnosticsSwiftPMTests
```

Result: passed; 38 tests.

Generated project membership:

```sh
just generate
```

Result: passed.

Local-control endpoint runtime behavior:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/LocalControlEndpointTests
```

Result: passed; 74 tests.

Nvim runtime routing:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNvimTests
```

Result: passed; 23 tests.

File-preview regression coverage:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
```

Result: passed; 14 tests.

Trace coverage:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTraceTests
```

Result: passed; 12 tests.

Debug app build:

```sh
just build-debug-app
```

Result: passed; `Ibudo/tool-integrations` was copied into the debug app resources.

Task 8 plugin smoke checks:

```sh
nvim --headless -u NONE -n --cmd 'set rtp+=Ibudo/tool-integrations/ibudo.nvim' +'runtime plugin/ibudo.lua' +'lua print(vim.g.loaded_ibudo_nvim)' +qa
nvim --headless -u NONE -n --cmd 'set rtp+=Ibudo/tool-integrations/ibudo.nvim' +'lua require("ibudo").open_path("README.md")' +qa
rg -n 'context_generation_mismatch|retried|open_file_current_window|open_file_vertical_split|open_file_horizontal_split' Ibudo/tool-integrations/ibudo.nvim/lua/ibudo/init.lua
out="$(git ls-files --others --exclude-standard -- ':!docs/**' -z | xargs -0 -I{} sh -c 'git diff --no-index --check /dev/null "$1" || true' sh {})"; test -z "$out"
```

Results: headless load printed `1`; endpoint-unavailable fallback reported `Ibudo: endpoint unavailable.`; retry and capability scan found the expected strings; untracked code/resource whitespace check passed with empty output.

Fast-event callback regression:

```sh
tmpdir=$(mktemp -d /tmp/ibudo-nvim-fast-event.XXXXXX)
sock="$tmpdir/control.sock"
python3 -c 'import socket,sys
p=sys.argv[1]
s=socket.socket(socket.AF_UNIX)
s.bind(p)
s.listen(1)
conn,_=s.accept()
conn.recv(65536)
conn.sendall(b"{\"ok\":true,\"data\":{\"context_generation\":1}}")
conn.close()
s.close()
' "$sock" &
pid=$!
for i in $(seq 1 50); do [ -S "$sock" ] && break; sleep 0.05; done
IBUDO_SOCKET_PATH="$sock" IBUDO_APP_BOOT_ID=boot IBUDO_WORKSPACE_ID=workspace-1 IBUDO_WORKSPACE_TAB_ID=tab-1 IBUDO_PANE_ID=pane-1 nvim --headless -u NONE -n --cmd 'set rtp+=Ibudo/tool-integrations/ibudo.nvim' +'runtime plugin/ibudo.lua' +'sleep 200m' +qa
rc=$?
wait "$pid" 2>/dev/null || true
rm -rf "$tmpdir"
exit "$rc"
```

Result: passed; the reproduced `E5560: Vimscript function "getcwd" must not be called in a fast event context` no longer occurs.

Nvim heartbeat payload and fallback regression:

```sh
nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
IBUDO_NVIM_PLUGIN_ROOT=/Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo.nvim nvim --headless -u NONE -i NONE -n -S scripts/ibudo-nvim-smoke.lua +qa
swift test --filter LocalControlEnvelopeSwiftPMTests
just build-debug-app
find /Users/asyl/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app/Contents/Resources/tool-integrations/ibudo.nvim -maxdepth 3 -type f | sort
```

Results: passed; source and bundled plugin smoke checks confirmed heartbeat and unregister payloads encode as `{}`, app-level `nvim_instance_stale` rejections trigger native edit fallback for resolved local paths while reporting the rejection, endpoint-unavailable requests still use native fallback, 29 local-control envelope tests passed, the debug app built, and the bundled nvim resource contains only `lua/ibudo/init.lua` and `plugin/ibudo.lua`.

Whitespace and scope scans:

```sh
git diff --check
git ls-files --modified --others --exclude-standard -- ':!docs/**' -z | xargs -0 rg -ni '(ArgumentParser|CompletionScript|CommandLine|public CLI|ibudo [a-z]|tmux|select_pane|directional|edge navigation|line/column|line_column|cursor_position|lnum|SFTP|remote file|remotePreview|FileTreePanel|DirectoryTree|FileWatcher|Watcher|FileSearchIndex|Composer|GitBadge|blind nvim|socket scan|process title|terminal byte|scrollback)'
git ls-files --modified --others --exclude-standard -- ':!docs/**' -z | xargs -0 rg -n '(fileContents|selectedText|rawBuffer|rawNvim|rpcPayload|apiToken|accessToken|credential|secret)'
```

Results: passed; whitespace check and both scans produced no output.

Documentation closeout checks:

```sh
git diff --check -- docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
git diff --no-index --check /dev/null docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md
pattern="$(printf '%s' 'T' 'BD|TO' 'DO|FIX' 'ME|un' 'clear|[?][?]|place' 'holder|may' 'be|should ' 'decide')"
rg -n "$pattern" docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md docs/specs/2026-06-02-ibudo-task-completion.md
```

Results: passed after this document and the tracker row were written; whitespace checks and reserved-word scan produced no output.

## Review Evidence

- Task 8 spec re-review: passed after capability strings and stale-generation retry behavior were verified.
- Task 8 quality re-review: no critical or important blockers; minor residual risks are client-side timeout absence in the Lua plugin request path, unbounded local-peer reads before nvim RPC identity validation, and broad test-target resource copying.

## Manual Runtime Acceptance

Manual running-app and nvim acceptance is user-owned and is not claimed here.

Checks still owned by manual acceptance:

- Load bundled `ibudo.nvim` in nvim inside an Ibudo local terminal pane and verify `context.current` reports `cwd_source = nvim_plugin`.
- Change nvim cwd or current buffer and verify Ibudo context updates without restarting the terminal.
- From Ibudo, open a trusted local file in registered nvim using current window, vertical split, and horizontal split.
- Pre-open a file in nvim, invoke `tool.nvim.open_file` for that path from Ibudo, and verify existing-buffer reuse.
- From nvim, request Ibudo preview panes for current buffer, selected/path-under-cursor, and explicit trusted local path.
- Repeat a nvim-to-Ibudo preview request for the same path and verify the existing matching preview pane is focused.
- Stop or unload the plugin and verify terminal and nvim continue working while context falls back.
- Verify untrusted, stale, out-of-context, invalid path, unavailable app, and failed RPC cases return stable errors without changing provider state or panes.

## Deferred Scope

- `terminal-context.03`, `terminal-context.05`, `composer.04`, `command-system.06`, file tree/search/watcher, Git badges, public CLI behavior, tmux/navigation helpers, line/column routing, selected-text transfer, remote SSH helper routing, and file-preview rendering changes remain out of scope.
- No blind nvim socket discovery, process-title inference, terminal byte injection, scrollback capture, user nvim config mutation, plugin-manager mutation, shell config mutation, or dotfile write was added.
- Nvim provider state remains runtime-only and is not persisted in session restore.
