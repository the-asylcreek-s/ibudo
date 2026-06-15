# Ibudo Terminal 02 Completion Evidence

Date: 2026-06-15

Task: `terminal.02` Local Terminal Pane Lifecycle

## Completed

- Added `IbudoTerminalRuntime` as a real target with a `libghostty-spm` backed adapter path and deterministic unavailable/headless adapters for tests.
- Added terminal pane contracts for requested/effective cwd, terminal startup intent, and `terminal.when_last_pane_exits`.
- Threaded terminal context through pane records, split-created panes, new workspace tabs, replacement panes, and action-context cwd projection.
- Added AppShell pane-content renderer injection so terminal panes can host injected AppKit terminal views while non-terminal panes keep placeholders.
- Implemented a terminal runtime registry keyed by `PaneContentID` for prepare, host, focus, resize, close, destroy, process-exit, lifecycle state, stale-callback protection, and debug snapshots.
- Routed initial terminals, split-created terminals, new-tab terminals, focus, resize, and host repair through runtime bootstrap wiring.
- Added terminal close confirmation handling and shell-exit routing with last-pane `new_terminal` and `close_workspace_tab` policies.
- Added terminal lifecycle traces and low-volume Activity Events for failures, confirmation blocks, process-exit mutations, and last-pane replacement failures.
- Kept Ghostty-specific imports and types isolated to `IbudoTerminalRuntime`; app and test target package-product linkage is build plumbing, not ownership permission for non-terminal modules.

## Evidence

- `TerminalPaneContractsTests` verifies terminal context fallback and last-pane exit policy defaults.
- `TerminalExitPolicyConfigTests` verifies `terminal.when_last_pane_exits` config parsing.
- `WorkspaceTabTerminalContextTests` verifies initial cwd, split/new-tab inheritance, invalid cwd fallback recording, fresh replacement pane IDs, and non-terminal rejection.
- `TerminalRuntimeRegistryTests` verifies idempotent prepare, stale process-exit handling, destroyed/failed handle retirement, focus/resize routing, unavailable adapter behavior, lifecycle traces, redaction, and Ghostty import isolation.
- `PaneContentRendererTests` verifies injected terminal rendering, non-terminal placeholders, SSH placeholders, focus requests, and AppShell import boundaries.
- `TerminalRuntimeBootstrapTests` verifies initial/split/new-tab preparation, focus routing, resize routing, host reattachment/repair, invalid cwd fallback, traces, and surface failure Activity Events.
- `TerminalRuntimeClosePolicyTests` verifies allowed close, confirmation-required close, confirmed retry, workspace-tab close, shell-exit close, last-pane replacement, close-workspace-tab policy, focus restoration, and Activity Events.
- `GhosttyTerminalRuntimeSPMTests` verifies `libghostty-spm` linkage, Ghostty-backed launch context, close confirmation, surface failure reporting, and diagnostic host fallback.
- User visual acceptance on June 15, 2026 confirmed the Ghostty-backed terminal is interactive, accepts typed input, and runs commands.

Focused verification:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-docs-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/TerminalPaneContractsTests -only-testing:IbudoTests/TerminalExitPolicyConfigTests -only-testing:IbudoTests/WorkspaceTabTerminalContextTests -only-testing:IbudoTests/TerminalRuntimeRegistryTests -only-testing:IbudoTests/PaneContentRendererTests -only-testing:IbudoTests/TerminalRuntimeBootstrapTests -only-testing:IbudoTests/TerminalRuntimeClosePolicyTests -only-testing:IbudoTests/GhosttyTerminalRuntimeSPMTests -only-testing:IbudoTests/ModuleBoundaryDescriptorTests -only-testing:IbudoTests/WorkspaceTabActionContextTests
```

Result: passed on June 15, 2026, with exit status 0. Xcode resolved `libghostty-spm` as `GhosttyKit` 1.2.3.

Full verification:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-02-full-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Result: passed on June 15, 2026, with exit status 0.

Formatter and lint evidence:

```sh
swift-format format --in-place --parallel <unstaged Swift files>
swiftlint lint --fix --no-cache <unstaged Swift files>
swiftlint lint --no-cache <unstaged Swift files>
```

Result: `swift-format` and `swiftlint --fix` completed successfully on the unstaged Swift files. The final SwiftLint verification exits 2 on non-autocorrectable structural rules: file length, type length, function length, function parameter count, closure parameter position, and complexity.

## Notes

- The full Ghostty config sandwich remains `terminal.03`.
- Terminal key/clipboard behavior remains `terminal.04`.
- Terminal metadata signals such as reported cwd/title remain `terminal.05`.
- SSH terminal lifecycle, persistence/restore, composer sends, file surfaces, browser panes, and Git surfaces remain later tasks.
