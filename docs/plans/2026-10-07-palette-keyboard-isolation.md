# Palette keyboard isolation implementation plan

> **For agentic workers:** Execute this as one cohesive integration task, followed by spec compliance and quality review. Do not commit.

**Goal:** While the command palette is open, keyboard input can operate the palette but cannot invoke shortcuts or move focus in the workspace underneath it.

**Architecture:** Enforce palette ownership at the existing event-routing and native-menu boundaries. Distinguish the active palette field editor from logical palette ownership so editing remains native. Keep palette action execution and focus restoration in their existing lifecycle.

**Tech stack:** Swift, AppKit, SwiftUI, Swift Testing, XCTest.

**Source specification:** User's modal-keyboard requirement and the current chat's routing, focus, and test audit.

## Contract

- The palette owns keyboard input in its actual host window, including the interval before its search field becomes first responder. Detached/unrelated windows must not inherit a global keyboard lock merely because the palette is open elsewhere.
- Allow text entry, selection, deletion, clipboard, undo/redo, Option/dead-key input, and IME composition only into the active palette editor.
- Preserve palette Up/Down, Option-Up/Down, Command-Up/Down, Return, Escape, and Command-K behavior. The nested actions popup owns input while open; Escape returns to root search before closing the whole palette.
- Tab and Shift-Tab stay within the active palette. Keeping the current search editor focused is sufficient; no new focusable controls are required.
- Consume non-palette Ibudo shortcuts, including settings, workspace/tab/pane/browser/Git/composer actions, user remappings, repeated palette-opening shortcuts, and leader sequences. Repeated palette-opening shortcuts must not reset search or capture focus again.
- Preserve native macOS quit, hide, hide others, minimize, and OS-owned app switching. Do not treat settings as an exception.
- Native menu equivalents and duplicate event delivery cannot bypass a consumed event. Unknown/unadaptable key events must not reach underlying controls; legitimate input-method events must still reach the active palette editor.
- A separate underlying form's local monitor or diff-comment exemption cannot outrank palette ownership.
- Explicitly selected palette actions retain their existing close-before-dispatch behavior, confirmation handoff, focus restoration, and async error reopening. Do not add a global action-dispatch prohibition.
- Pending leader actions cannot fire after palette takeover. Preserve existing timeout generations and cancellation behavior.

## Ownership and constraints

One implementation worker owns the cohesive keyboard isolation change and its directly related tests. The orchestrator owns this plan, review coordination, and independent final verification. Spec and quality reviewers are read-only.

The composer-palette work is part of the baseline at `6eaa781`. Do not revert, stage, commit, reformat, or otherwise change unrelated work. Avoid editing its runtime-composition files unless a necessary integration is identified and coordinated. Keep this work on `feat/palette-keyboard-isolation`; no additional worktree is required.

Modify as necessary:

- `IbudoCommands/ShortcutRouter.swift` and `HostShortcutPolicy.swift`: palette ownership and allowed routing outcomes.
- `IbudoAppShell/Commands/AppShortcutMonitor.swift`, `ShortcutEventAdapter.swift`, and `AppShellRouteContextProvider.swift`: installed event consumption, raw-event boundary, actual editor/window ownership.
- `IbudoAppShell/Focus/FocusTransitionCoordinator.swift` and `FocusResponderAdapter.swift`: reuse existing focus identities; keep ordinary pane/input ownership intact.
- `IbudoAppShell/CommandPalette/CommandPaletteSearchField.swift` and `CommandPaletteOverlay.swift`: host/editor registration, native input, nested focus, Tab containment. A small cohesive palette input helper is allowed if needed for file size or ownership.
- `Ibudo/CommandRoutingLaunchBootstrap.swift`, `CommandRoutingEventDispatch.swift`, and `IbudoAppCommands.swift`: native equivalents, menu fallback, diff exception, leader timeout context.
- `IbudoAppShell/Git/GitHubCreatePullRequestForm.swift`: prevent its Tab monitor from claiming another active surface's editor.
- `Ibudo/IbudoApp.swift` / `NativeWorkspaceTabWindowFactory.swift`: discovery targets for window registration; change only if required.
- ADR 12 and ADR 25: document the modal palette contract and system-command exceptions without rewriting unrelated decisions.

Do not rewrite Ghostty, browser input, the action dispatcher, or palette controller lifecycle unless evidence establishes a direct necessity. Existing controller close-before-dispatch behavior is intentional. Root-open idempotency cleanup is unnecessary if keyboard invocations are blocked at entry.

## Task 1: Reproduce and implement complete keyboard isolation

1. Inspect current owning files and reproduce the installed-monitor consumption problem through a focused automated test before fixing it. This is application code, so local-state cleanup cannot correct the callback's `nil` fallback behavior.
2. Establish actual palette host-window and active-editor ownership using existing AppKit controls/shared field-editor delegates. Avoid a second broad focus state machine.
3. Implement the contract across monitor, router, native/menu boundaries, palette input, and the two identified bypass paths. Do not rely on local-monitor registration order.
4. Add meaningful regressions at the lowest real seam. At least one test must use installed AppKit event delivery rather than calling `handle` directly, and hosted integration must exercise palette plus native menu/key-equivalent dispatch.
5. Update directly conflicting expectations that allow menu fallback and unconstrained Tab. Preserve non-palette routing behavior.
6. Update target membership only for cohesive new files/suites where needed, regenerate the Xcode project, and run focused verification.

Replan if actual palette window ownership cannot be resolved without changing presentation architecture, if preserving native editing requires broad application event interception, or if concurrent work overlaps required edits. Report the specific blocker before broadening scope.

## Required evidence

- Red/green evidence for the installed callback and background keyboard action isolation, where a correct test seam exists.
- Root and nested palette: typing/navigation/clipboard/IME continue; Tab/Shift-Tab remain inside; blocked shortcuts leave background state and palette query unchanged.
- Opening focus gap, stale focus callbacks, closing/restoration, actual host versus another window, repeated opening shortcut, and pending leader timeout are covered.
- Native menu paths cannot dispatch background actions; a selected palette action still executes once after dismissal.
- PR form Tab handling does not steal the palette editor, and diff-comment Command-Return cannot bypass palette ownership.
- Runtime automated inspection uses `IbudoDebug` only, with task-owned windows/fixtures where possible. Do not interact with the user's working Ibudo app. Manual UX acceptance remains the user's.

## Verification and review

Run relevant subsets, not every unrelated suite:

```sh
swift test --no-parallel --filter 'ShortcutRouterSwiftPMTests|HostShortcutPolicySwiftPMTests'
just focused-test IbudoUnitTests IbudoUnitTests/AppShortcutMonitorTests
just focused-test IbudoUnitTests IbudoUnitTests/CommandPaletteOverlayTests
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/NativeShortcutBridgeTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests
swiftlint lint --no-cache --only-rule file_length
```

New cohesive test suites may replace broad selectors. Use `just focused-test` for Xcode, shared DerivedData, serial workers, and `-enableCodeCoverage NO`. For unchanged reruns prefer build-for-testing once and test-without-building. Run Swift/Xcode commands unsandboxed under this session's unrestricted execution policy. Do not place build artifacts in `/private/tmp`.

SwiftLint file-length errors are blockers; warnings are accepted. Do not suppress rules or change thresholds. Existing `+ViewMenu.swift` is near the limit, so new hosted event coverage belongs in a cohesive suite. Update `project.yml` when required and run `just generate` after adding/moving project files.

After implementation, a fresh spec reviewer checks the contract against source and evidence. Resolve findings, then a fresh quality reviewer checks correctness and regressions. Resolve and re-review findings before final independent verification. No commit, push, PR, installation, or release is part of this task.

## Completion evidence

- Spec compliance and final quality reviews approved after correcting IME/Control input delivery, non-palette modal delivery, cross-window event replay, and pending-leader system-command handling.
- Final focused checks passed: 61 SwiftPM router/host tests, 208 unhosted unit tests, 57 component tests, and 53 hosted integration tests.
- Installed-event regressions demonstrated failures before correction for monitor consumption, background shortcut isolation, text/navigation handling, modal controls, replay, and leader cancellation.
- Repository-wide file-length lint exited 0 with 67 warnings and no errors. Diff whitespace check passed.
- Evidence logs are retained in `.build/palette-isolation/`. Changes are unstaged and uncommitted on `feat/palette-keyboard-isolation`.
- Automated AppKit/hosted evidence does not establish manual interaction quality with real IME candidate windows. No app installation or production Ibudo interaction was performed.
