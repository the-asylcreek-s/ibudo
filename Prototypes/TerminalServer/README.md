# Ibudo terminal server experiment

This worktree contains a standalone native app and a persistent terminal server. It is a disposable experiment, not a production backend selection.

The lab now uses a copied snapshot of production's Maple Mono/Gruvbox appearance with Ibudo's regular glass background. It survives reconnect with identical native terminal pixels. See [APPEARANCE.md](APPEARANCE.md) for evidence and the distinction between this copy and future production config loading.

The [current fidelity results](DIRECT-FIXES.md) show direct Ghostty passing the selected full-screen, native-history, input and query checks. Tmux keeps real Vim and less usable across reconnects but retains native-scrollback and query gaps. The [earlier comparison](FIDELITY.md) preserves the defects that led to these fixes.

The core premise is proven in this experiment: a server-owned PTY with headless Ghostty can reconnect through Ibudo's native renderer. Both backends pass the 16 automated checks and a separate whole-app termination/relaunch check. The recorded results are in [evidence/verification.json](evidence/verification.json) and [evidence/app-relaunch.json](evidence/app-relaunch.json).

| Observed behavior | Direct Ghostty | Private tmux |
| --- | --- | --- |
| Destroy and recreate the native renderer | Pass | Pass |
| Restore primary and active alternate screen | Pass | Pass |
| Return from alternate screen to stored primary | Pass | Pass |
| Preserve shell PID and output produced while detached | Pass | Pass |
| Native text input and Ctrl-C during continuous output | Pass | Pass |
| Resize native grid and verify actual child PTY dimensions | Pass | Pass |
| Exactly one reply to a cursor-position query | Pass | Pass |
| Terminate and relaunch the entire app | Pass | Pass |

The whole-app check replaced app PID 17902 with 18502. Server PID 17901 and shell PIDs 17904 and 18039 stayed unchanged. Unique markers, red/green text and Unicode survived; the saved native PNGs were inspected. This proves continuity and the tested rendering behavior, not pixel-identical restoration of every terminal state. The tmux restart capture also contains earlier lines above the marker after reattachment and resize; viewport/scrollback parity remains unproven.

The follow-up fixes now pass the direct Ghostty fidelity suite, including native history, cursor continuation, mode-aware input and all 15 selected queries. Both backends also pass the original checks after accumulated history. Tmux retains its native-scrollback and query gaps. See [DIRECT-FIXES.md](DIRECT-FIXES.md) for current results and [FIDELITY.md](FIDELITY.md) for the preserved pre-fix comparison.

Run from this worktree:

```sh
just terminal-prototype
just terminal-prototype --verify
just terminal-prototype --verify-fidelity
just terminal-prototype --no-build
just terminal-prototype --stop
```

The first build downloads pinned Ghostty source and Zig 0.15.2 from their official projects. It needs Go, Python 3, tmux, Xcode, xcodegen and just. The tested tmux version is 3.8. Subsequent builds reuse `.build/terminal-server` (server) and `.build/terminal-prototype` (lab app). If the server build changes, the launcher refuses to reuse the old process. Stop the disposable server explicitly, then launch again. Stopping the server ends its test shells; closing the app only detaches.

## Isolation

- Worktree: `/Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo`.
- App: `.build/terminal-prototype/IbudoTerminalLab.app`, with bundle ID `com.ibudo.app.terminal-lab`.
- Runtime root: `~/Library/Application Support/IbudoTerminalLab`.
- Separate shell home, working directory, Unix sockets, tmux server, logs and evidence. Shells use `zsh -f` with a clean environment. tmux loads `/dev/null` as its configuration.
- This target does not run Ibudo startup or open any Ibudo database. Database ownership and managed SSH are outside this experiment.
- No installed app replacement, service registration, production preference changes or commits.
- Xcode uses the repository's shared DerivedData directory with the unique lab target. Headless build products remain inside the worktree.

## Two paths through the same renderer

```text
Native AppTerminalView / InMemoryTerminalSession
                    |
             JSONL Unix socket
                    |
          persistent Go lab server
             /              \
      direct backend       tmux backend
      server-owned PTY     private tmux server owns PTY
      headless Ghostty     tmux owns terminal state
      snapshot + output    fresh tmux attach/redraw
```

For direct Ghostty, the server parses PTY output even when no viewer exists. An attach serializes terminal state and subscribes to subsequent output under the same lock. The app destroys its old native surface and reconstructs a fresh one from that snapshot. Shells and processes live independently of the app.

For tmux, the Go server starts a private session. Each viewer connection creates a separate tmux attach carrier. Disconnect closes the carrier while tmux keeps the actual shell alive. Both paths use the existing native Ghostty renderer; neither launches a shell in the app.

## Integration findings

Headless Ghostty is pinned to `9f62873bf195e4d8a762d768a1405a5f2f7b1697`. The native renderer uses the repository's existing `storage.1.2.3` binary. These are different versions, so replay compatibility needs runtime checks.

The upstream allocating formatter exports the active screen. The experiment patches the pinned formatter to include the primary screen beneath an active alternate screen. The patches live in `TerminalServer/Patches/ghostty-vt/` and apply to a build-local checkout.

Native snapshot replay exposed a lock inversion between `receive` and a resize callback. The worktree splits surface ownership and cell metrics locks in `InMemoryTerminalSession`. A large palette snapshot also filled Ghostty's app mailbox while the main thread fed the parser. The prototype drains app events between bounded input batches. These changes require production review before promotion.

The direct server answers terminal queries. The native presentation parser must not answer the same queries again. A small streaming filter removes the query families exercised here before native replay. This proves a route but is not a complete production protocol. A typed distinction between user input and terminal-generated replies would be preferable.

Zig 0.15.2 could not resolve arm64 entries in this machine's newer SDK metadata. `scripts/zig-sdk-shim.py` prepares a private SDK metadata view under the build directory. It does not edit the installed SDK.

## Scope of the evidence

The automated check saves native viewport text, actual rendered PNGs, process IDs, surface generations and check results under the runtime root's `evidence` directory. Read `verification.json` for the latest result rather than treating a completed run as a pass.

The accepted run is copied into this directory's `evidence/` folder so later experiments do not overwrite it. The native build, Go parser tests, live PTY smoke test and repository `file_length` lint passed. Lint reported 66 warning-level findings and no errors. The quality reviewer inspected isolation, lifecycle and evidence and identified issues that were corrected before this run.

The live smoke also exchanges 128 KiB of input while the child writes 256 KiB before reading. This caught and verifies the fix for PTY input holding the parser-state lock. It is not a throughput benchmark.

The initial resize failure came from AeroSpace's tiled window sizing. The Resize button now changes the terminal panel inside the window, and the child reports its actual PTY size. The initial direct query-test failure was a truncated long command; fixtures now run from short paths in the isolated state directory. Neither failure was treated as a backend pass.

This experiment does not prove network transport, authentication, multiple simultaneous writers, scrollback parity, graphics protocols, complete terminal-mode fidelity, server crash recovery, cross-platform packaging or performance under sustained load. Direct PTYs survive a client exit, not a server exit. tmux can outlive a broker crash, but this prototype has no broker recovery protocol and deliberately kills its private tmux server on an orderly stop.

The small JSON protocol and query filter are experimental. Server-side query replies are synchronous; an application flooding terminal queries without reading replies is outside the tested behavior. A production implementation also needs bounded queues, explicit flow control and reconnect semantics for terminal exit and server restart.
