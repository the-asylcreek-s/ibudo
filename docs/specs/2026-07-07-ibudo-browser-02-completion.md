# Ibudo browser.02 Completion

Date: 2026-07-08

Task: `browser.02` Basic Browser Pane

## Scope Completed

- Added durable browser pane context for URL, profile, title, committed URL,
  loading/progress/navigation metadata, and bounded error display.
- Added `IbudoBrowserRuntime` with WKWebView-owned runtime handles, profile data
  store lookup, navigation policy integration, WebKit metadata mirroring, load
  lifecycle diagnostics, and close release cleanup.
- Added browser pane creation and navigation through `browser.open_url` and the
  in-pane address field.
- Added app-shell renderer wiring so browser panes use the browser render path
  instead of the generic non-terminal placeholder.
- Added session projection and restore planning for browser panes while keeping
  hidden restored browser panes native until first runtime preparation.
- Added browser restore diagnostics: hidden restored panes emit sanitized
  `browser.restore_deferred`; first successful restored runtime preparation emits
  sanitized `browser.restore_loaded`.
- Kept browser panes non-terminal-like for terminal cwd, composer target, and
  terminal-context routing.

## Boundary Held

- No browser action family beyond the minimal `browser.open_url` entry point.
- No local-control browser allowlist entry.
- No browser automation, DOM scripting, screenshot, download, bookmark, history,
  devtools, custom permission prompt, popup manager, port-to-browser, PR/GitHub,
  remote loopback, tunnel, or browser profile-management work.
- WebKit subframe navigations that are not popup/new-window requests defer to
  WebKit policy instead of applying Ibudo top-level URL policy.

## Automated Evidence

```sh
swift test --filter BrowserRuntimeStoreSwiftPMTests
```

Result: passed 15 Swift Testing tests. This covers lazy browser handle creation,
URL denial, about:blank handling, metadata mirroring, load diagnostics,
external/new-window policy, permission denial defaults, runtime release, and
non-main-frame WebKit-default navigation policy.

```sh
swift test --filter IbudoBrowserRuntimeSwiftPMTests
```

Result: passed 17 Swift Testing tests across browser runtime store and browser
runtime diagnostics suites.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
```

Result: passed 6 XCTest tests. This covers `browser.open_url` pane creation,
targeted browser navigation, invalid URL/non-browser target rejection, browser
runtime release on close, restored deferred diagnostics without handle
creation, and restored loaded diagnostics on first runtime preparation.

```sh
git diff --check
```

Result: clean.

```sh
git diff --no-index --check /dev/null docs/specs/2026-07-07-ibudo-browser-02-completion.md
```

Result: produced no whitespace-error output. The command exits 1 for no-index
file differences; empty output is the whitespace signal for this untracked doc.

The exact suggested SwiftPM selector below matched zero tests in this checkout,
so it is not counted as passing behavior evidence:

```sh
swift test --filter IbudoBrowserRuntimeSwiftPMTests/BrowserRuntimeStoreSwiftPMTests
```

## Evidence Map

- Design: `docs/specs/2026-07-07-ibudo-browser-02-design.md`.
- Plan: `docs/plans/2026-07-07-ibudo-browser-02.md`.
- Core contracts: `IbudoCore/Browser/`.
- Runtime module: `IbudoBrowserRuntime/`.
- App runtime bridge: `Ibudo/Browser/`.
- App-shell render seam: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`.
- Pane model/session wiring: `IbudoPaneRuntime/`, `Ibudo/SessionPayloads.swift`,
  `Ibudo/SessionRestorePlanner.swift`, and `Ibudo/SessionSnapshotProjection.swift`.
- Browser action route: `IbudoCommands/Browser/` and
  `Ibudo/Browser/BrowserOpenURLRuntimeActions.swift`.
- Automated coverage: `SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests/`,
  `SwiftPMTests/IbudoCoreSwiftPMTests/BrowserContractSwiftPMTests.swift`,
  `SwiftPMTests/IbudoCommandsSwiftPMTests/BrowserActionSwiftPMTests.swift`,
  `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreBrowserSwiftPMTests.swift`,
  and `IbudoTests/RuntimeLaunchBootstrapBrowserTests.swift`.

## Final Verification

The final browser.02 verification matrix was rerun after the restore-diagnostic
and non-main-frame navigation policy fixes.

```sh
swift test --filter IbudoCoreSwiftPMTests/BrowserContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreBrowserSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/BrowserActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests
swift test --filter IbudoBrowserRuntimeSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests/ModuleBoundariesSwiftPMTests
```

Result: passed. The focused SwiftPM matrix covered browser contracts, browser
workspace-tab behavior, existing workspace-tab/terminal metadata behavior,
browser action registration, command catalog behavior, local-control rejection,
browser runtime behavior, and module boundaries.

```sh
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionRestorePlannerTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
```

Result: passed. `RuntimeLaunchBootstrapSessionRestoreTests` had one expected
skip for the optional SQLite inspection harness because
`IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL` was not set.

```sh
just build-debug-app
```

Result: passed and rebuilt `IbudoDebug.app`.

```sh
rg -n "evaluateJavaScript|takeSnapshot|download|bookmark|history|ports?\..*browser|browser.*ports?|pull request|github.*browser|remote.*browser|local-control.*browser" Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoBrowserRuntime SwiftPMTests IbudoTests project.yml
```

Result: no browser-scope hits. Matches were unrelated existing Git history,
focus-history, and workspace-tab history test symbols.

```sh
rg -n "browser\.navigate|BrowserNavigate|navigate.*browser|browser.*navigate|ActionID\(\"browser\.navigate\"|id: \"browser\.navigate\"" Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoBrowserRuntime SwiftPMTests IbudoTests project.yml
```

Result: no `browser.navigate` command/action registration. Matches were the
allowed diagnostic trace name, app-side address navigation callback, and session
persistence reason.

Manual UI smoke verification remains user-owned. This document does not claim
manual verification for WKWebView visual load quality, address-field
interaction, browser page typing, focus feel, host shortcut feel, or relaunch
behavior.

## Known Unfinished Follow-up

Restore-cycle WKWebView keyboard focus is still unresolved. After relaunch, a
restored browser pane can regain the visual pane focus indicator while the
WKWebView does not reliably accept keyboard input until the page body is clicked
again. This should be treated as unfinished follow-up work outside the
`browser.02` completion evidence above.

## Tracker Scope

Only `browser.02` is complete. `browser.03`, `browser.04`, `ports.02`,
`git-changes.09`, remote browser work, automation, and local-control browser
exposure remain out of scope.
