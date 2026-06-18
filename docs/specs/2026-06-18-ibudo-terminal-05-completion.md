# Ibudo Terminal 05 Completion Evidence

Date: 2026-06-18

Task: `terminal.05` Terminal Metadata Signals

## Completed

- Added typed terminal runtime metadata signals for cwd, title, progress, desktop notifications, command-finished, and shell-integration status.
- Exposed `requestedCWD`, `reportedCWD`, and `effectiveCWD` through terminal metadata snapshots, runtime debug snapshots, traces, and app-host diagnostics.
- Accepted local cwd reports into `reportedCWD` and `effectiveCWD`; invalid cwd reports are ignored and traced without clearing prior accepted cwd.
- Debounced title reports at 30 ms, coalesced pending title reports per pane, ignored empty/noisy/path-like titles, and preserved user title overrides.
- Guarded delayed title flushes so closed or destroyed panes do not receive stale title metadata, projection invalidations, or title-changed traces.
- Exposed desktop notification unread counts through shared notification metadata, runtime debug snapshots, and trace metadata.
- Kept terminal focus routed through the existing `pane.focus` path and last focused terminal-like pane state.
- Kept process-exit close policy owned by `TerminalExitRouter` while recording source, status, and duration diagnostics.
- Captured progress and command-finished callbacks as diagnostics-only metadata without raw terminal output.
- Recorded bounded Activity Events for desktop notifications and shell-integration unavailable reports where diagnostics policy allows.

## Evidence

- `TerminalMetadataSignal` carries cwd, title, progress, desktop notification, command-finished, and shell-integration status through the adapter and registry boundary.
- `TerminalMetadataCoordinator` applies cwd/title/progress/notification policy, updates pane/runtime metadata snapshots, records redacted traces, and invalidates title projections.
- `TerminalRuntimeRegistry` guards stale metadata callbacks and keeps transient runtime metadata when persistent pane metadata is synchronized.
- `TerminalNotificationMetadata.unreadCount` is part of the shared metadata contract and survives runtime debug snapshot sync.
- `WorkspaceTabStore` preserves program-title metadata while respecting `userTitleOverride`.
- `WorkspaceTabActionContextProjection` exposes terminal cwd diagnostics without importing terminal runtime modules into app shell.
- `TerminalExitRouter` remains the only process-exit close-policy owner.
- `CommandBoundarySwiftPMTests` cover app-shell import boundaries.

## Verification

Automated checks run during completion:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/TerminalConfigReloadCoordinatorTests/testReloadPreservesTerminalMetadataAndHandle
just focused-test IbudoComponentTests IbudoComponentTests/TerminalRuntimeClosePolicyTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just build-debug-app
just focused-test IbudoIntegrationTests IbudoIntegrationTests/TerminalMetadataAppHostTests
grep -n "terminalMetadataProjectionInvalidationObserver" Ibudo/IbudoApp.swift
grep -n "terminalMetadataVisiblePaneSync" Ibudo/IbudoApp.swift
```

Additional post-review checks:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/TerminalMetadataCoordinatorTests
just swiftpm-test
git diff --check
```

Result: passed. The final focused coordinator run executed 18 tests with 0 failures.

## Runtime Evidence

User-owned runtime verification confirmed:

- Real Ghostty cwd reporting after OSC 7.
- Real Ghostty title updates after debounce.
- Terminal surface focus updating app focus and last terminal-like context.
- Shell exit following the configured last-pane policy.
- Notification callbacks visible in traces or Activity Events without raw terminal output.
- Progress callbacks visible in traces without raw terminal output.

## Review Follow-Up

- Review found that debounced title flushes could write stale pre-mutation `titleSource` presentation metadata back into registry diagnostics.
- Added regression coverage for the no-user-override path where an accepted program title must produce `debugSnapshot.titleSource == .program`.
- Refreshed pane location after recording the program title before calling `updatePanePresentation`.
- Review found that notification redaction missed common prefixed secret keys such as `GITHUB_TOKEN` and `OPENAI_API_KEY`.
- Added SwiftPM redaction coverage for prefixed notification key-value pairs and widened key matching before notification snapshots or Activity Events store sanitized text.
- Review found that debounced titles emitted while the terminal runtime was live but pre-running could be dropped before surface attach.
- Added pending-surface title debounce coverage and changed the coordinator liveness guard to match the registry metadata-delivery contract.
- Renamed the app-host metadata test so it describes direct coordinator behavior instead of adapter-to-registry wiring.
- Independent follow-up review approved the title-source fix with no remaining findings.

## Deferred

- Downstream Files, Git, Ports, Restore, SSH, and command-intelligence consumers remain later tasks unblocked by `terminal.05`.
- Foreground-process-derived titles remain deferred until runtime evidence proves they are needed beyond OSC title policy.
- UI/runtime verification remains user-owned.
