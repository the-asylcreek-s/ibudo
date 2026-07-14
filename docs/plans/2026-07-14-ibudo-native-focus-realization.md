# Ibudo Native Focus Realization Implementation Plan

> Execute with the subagent-driven-development workflow. Each task receives a fresh implementer, spec reviewer, and quality reviewer. Do not commit, branch, push, or create a pull request unless the user explicitly requests it.

**Goal:** Make macOS responder acceptance—not coordinator intent—the proof of focus, while preserving exact browser address restoration after transient palette focus.

**Design:** `docs/specs/2026-07-14-ibudo-native-focus-realization-design.md`

**Baseline:** `main` at `c98b2728a7c30a64f3b178f0942cd2f84c983121`

## Task FOCUS-T1: Verified terminal responder handoff

**Defects:** FOC-001, FOC-002

**Likely files:**

- `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- `Ibudo/RuntimeLaunchBootstrap.swift`
- `Ibudo/TerminalRuntimeRegistry.swift`
- `Ibudo/GhosttyTerminalRuntimeAdapter.swift`
- focused tests under `IbudoTests/`

**Acceptance:** PO-04, PO-05, TC-01, TC-02; after five seconds the intended terminal still owns keyboard focus.

**Non-goals:** Browser, palette, composer, panel, SSH, persistence, rendering, or Bonsplit redesign.

### Steps

1. Add focused failing tests proving that an unattached terminal cannot report focus success and that a pending request is consumed only when the intended terminal is attached to the intended window.
2. Add cancellation coverage for a newer focus revision and removed/replaced target.
3. Run the focused tests and confirm the expected failures.
4. Implement the smallest lifecycle-based handoff. Prefer an explicit result that distinguishes realized, pending, and rejected focus over timers or duplicate retries.
5. Publish keyboard ownership/accent only after verified `NSWindow.firstResponder` acceptance.
6. Remove only the duplicate blind retry made unnecessary by the verified lifecycle handoff.
7. Run focused tests, then the smallest affected suite.
8. Run the FOCUS-T1 spec review; fix any issue with the same implementer and re-review.
9. Run the FOCUS-T1 quality review; fix any issue with the same implementer and re-review.
10. Rebuild and relaunch `IbudoDebug`; use Computer Use to verify new split focus, tab-cycle restoration, two-terminal contention, and the five-second no-steal check. Inspect `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` for responder acceptance preceding ownership publication.

## Task FOCUS-T2: Exact pane-owned responder restoration

**Defect:** FOC-003

**Likely files:**

- `IbudoAppShell/Focus/FocusSnapshot.swift`
- `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`
- `IbudoTests/FocusTransitionCoordinatorTests.swift`
- command-palette controller tests if required

**Acceptance:** PA-02 and OI-06. Terminal, composer, and clicked WebKit input palette restoration remain working.

**Non-goals:** DOM element identity tracking, WebKit autofocus policy, browser navigation, palette search performance, or a generalized focus rewrite.

### Steps

1. Add a focused failing test with a browser-owned field editor proving that the snapshot retains its owning address control and restores it before pane fallback.
2. Add stale-control coverage proving that pane fallback still occurs when the captured responder is invalid.
3. Run the focused tests and confirm the expected failures.
4. Preserve the exact restorable responder for pane-owned input without reclassifying it as a global native input.
5. Attempt exact responder restoration first; dispatch generic pane focus only on stale/rejected restoration.
6. Run focused tests and the smallest affected suite.
7. Run the FOCUS-T2 spec review; fix any issue with the same implementer and re-review.
8. Run the FOCUS-T2 quality review; fix any issue with the same implementer and re-review.
9. Rebuild and relaunch `IbudoDebug`; use Computer Use to verify the clicked browser address field, clicked WebKit input, terminal, and composer across palette dismissal and five seconds. Inspect the debug trace for the captured responder and successful restoration.

## Final verification

1. Run whitespace and diff checks.
2. Run all directly affected focused tests with coverage disabled and serial Xcode execution.
3. Build `IbudoDebug` using the shared DerivedData path.
4. Execute the authoritative manual matrix unchanged from the design document. Mark SSH-only scenarios inconclusive rather than connecting to a host.
5. Inspect `~/Library/Logs/IbudoDebug/runtime.trace.ndjson` for delayed or conflicting claims.
6. Ask one fresh final reviewer to inspect the complete uncommitted implementation against the design, plan, and matrix.
7. Report confirmed working, inconclusive, unresolved, and intentionally deferred scenarios separately. Leave all changes uncommitted.
