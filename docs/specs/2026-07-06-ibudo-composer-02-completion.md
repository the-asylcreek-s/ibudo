# Ibudo Composer 02 Completion Evidence

Date: 2026-07-08

Task: `composer.02` Basic Composer UI And Send Targets

Design: `docs/specs/2026-07-06-ibudo-composer-02-design.md`

Plan: `docs/plans/2026-07-06-ibudo-composer-02.md`

## Completed Scope

- Added a real selected-tab composer drawer backed by tab-owned draft,
  visibility, compact/expanded presentation, target availability, and inline
  send error state.
- Added composer action descriptors and handlers for toggle, expand, compact,
  clear, and send.
- Wired runtime-backed composer actions through the app runtime, command
  palette, AppShell, native workspace windows, selected-tab projection, and
  terminal runtime paste delivery.
- Replaced the placeholder drawer with a focusable plain-text composer surface
  using the app font, subtle placeholder text, target/status row, icon tooltip
  controls, clear/send controls, and inline unavailable/error feedback.
- Sends preserve exact authored text and deliver through
  `TerminalRuntimeRegistry.pasteText(_:to:)` for terminal-like targets.
- Successful sends clear only the submitted draft, keep the drawer open, and
  restore focus to the target terminal-like pane when it still exists.
- Failed or unavailable sends preserve draft text, drawer state, visibility, and
  target context while surfacing a bounded inline reason.
- Non-terminal focus does not retarget composer send; missing or stale
  terminal-like targets produce an unavailable state.
- Composer draft and presentation remain session-only and excluded from normal
  session snapshots.
- Escape while composer is focused remains native/AppKit passthrough; the
  accepted behavior is that Escape does not close the composer.

## Additional Accepted Fixes

- Added consumed focus-request tracking so a mounted composer focus nonce is not
  replayed by later SwiftUI updates, metadata refreshes, or terminal command
  completion.
- Separated command-palette search surface context from composer delivery
  target context. Palette search uses the captured focus owner, while
  `openedContext` still carries terminal target metadata for composer send.
- Added coordinator-owned restorable focus handles and focus revisions so stale
  palette restores are cancelled when another focus claim wins.
- Changed superseded restore traces to `cancelled` with
  `diagnostic.code = focus_restore_superseded`, rather than reporting expected
  stale restores as failures.
- Added an explicit central composer focus claim for `composer.toggle` when it
  opens the drawer. The claim clears pane visual focus immediately and
  supersedes the palette's captured terminal restore before the AppKit text view
  completes first-responder focus.
- Preserved user-accepted UI behavior: composer opens from the palette, focuses
  predictably, palette focus is exclusive while open, focus returns to the
  stolen-from owner when appropriate, and composer send through the palette does
  not leave the target pane blurred afterward.

## Verification Commands

Focused checks run during the final implementation and focus-fix closeout:

```sh
git diff --check
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteControllerTests
just focused-test IbudoUnitTests IbudoUnitTests/ComposerActionTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testPaletteRootSearchUsesComposerSurfaceWithoutDroppingTerminalTarget
```

Results:

- `git diff --check`: exited 0.
- `FocusTransitionCoordinatorTests`: passed 27 tests, 0 failures after adding
  composer explicit-claim coverage.
- `CommandPaletteControllerTests`: passed 36 tests, 0 failures after
  coordinator-owned restoration coverage.
- `ComposerActionTests`: passed 1 test, 0 failures for dispatch-context handoff
  into composer-open focus handling.
- Palette surface-context component guard: passed 1 test, 0 failures.

Runtime trace evidence from `~/Library/Logs/IbudoDebug/runtime.trace.ndjson.1`
after user UI verification:

- `focus.transition.explicit_claim` recorded
  `focus.reason = composer_action`, `focus.owner.restored = composer`,
  `focus.revision.previous = 7`, and `focus.revision.current = 8`.
- The following palette restore recorded
  `diagnostic.code = focus_restore_superseded`, `status = cancelled`, captured
  revision `7`, and current revision `8`.
- The cancelled restore left `focus.owner.restored = null` and
  `pane.focused.id = null`, confirming the terminal was not visually restored
  after composer opened.

## Evidence Map

- Core composer contracts:
  `IbudoCore/Composer/ComposerContracts.swift`.
- Tab-owned composer state, projection, target availability, and mutations:
  `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`,
  `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`, and
  `IbudoPaneRuntime/WorkspaceTabs/ComposerTargetResolver.swift`.
- Composer command contracts:
  `IbudoCommands/Composer/ComposerActionHandlers.swift`,
  `IbudoCommands/BuiltInActions.swift`, `IbudoCommands/ActionDescriptor.swift`,
  and `IbudoCommands/RootSearch/ActionRootSearchSource.swift`.
- Runtime-backed send, focus, and trace wiring:
  `Ibudo/ComposerActionRuntimeHandlers.swift`,
  `Ibudo/RuntimeLaunchBootstrap.swift`, `Ibudo/IbudoApp.swift`,
  `Ibudo/NativeWorkspaceTabWindowFactory.swift`, and
  `Ibudo/WorkspaceTabActionContextProjection.swift`.
- Drawer UI and focus request handling:
  `IbudoAppShell/AppChrome/AppShellRegions.swift`,
  `IbudoAppShell/AppChrome/AppShellView.swift`,
  `IbudoAppShell/AppChrome/AppChromeDescriptors.swift`,
  `IbudoAppShell/Windowing/MainWindowView.swift`, and
  `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`.
- Palette and focus coordination:
  `IbudoAppShell/CommandPalette/CommandPaletteController.swift`,
  `IbudoAppShell/CommandPalette/CommandPaletteSurfaceContextDeriver.swift`,
  `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`,
  `IbudoAppShell/Focus/FocusSnapshot.swift`, and
  `IbudoDiagnostics/FocusTransitionTraceRecorder.swift`.
- Focused regression tests:
  `IbudoTests/FocusTransitionCoordinatorTests.swift`,
  `IbudoTests/CommandPaletteControllerTests.swift`,
  `IbudoTests/Commands/ComposerActionTests.swift`, and
  `IbudoTests/RuntimeLaunchBootstrapTests+CommandPalette.swift`.

## Deferred Scope

- Target picker, target pinning, broadcast send, per-target drafts, and target
  persistence remain deferred.
- General paste-target service, snippet insertion, snippet sends through
  composer, and snippet placeholder expansion remain deferred to later composer
  tasks.
- File preview chips, diff chips, comment chips, image attachments, drag/drop
  import, preview, copy output, selected-text-only send, send history, recall,
  queues, model selectors, approval flows, and cloud handoff remain deferred.
- Browser input targeting, native text-input targeting outside the composer,
  file preview targeting, Changes targeting, sidebar targeting, and settings
  targeting remain deferred.
- Persistent composer drafts, crash recovery, storage schema changes, restore
  planner composer hydration, and normal restart restore remain deferred.
- Bracketed-paste encoder work beyond the existing terminal runtime paste path
  remains deferred.
