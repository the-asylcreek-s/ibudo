# Ibudo Native Focus Realization Design

Date: 2026-07-14
Status: Approved for implementation
Baseline: `main` at `c98b2728a7c30a64f3b178f0942cd2f84c983121`

## Goal

Improve focus reliability while reducing coordination logic. macOS AppKit remains the source of truth for keyboard focus. Ibudo records focus ownership only after the requested responder is attached to the intended window and accepted as `NSWindow.firstResponder`.

## Design

The focus coordinator retains two responsibilities:

1. Hold a short-lived focus intent while a pane surface is being installed.
2. Restore the exact captured responder after a transient surface closes, with pane focus as the fallback.

It must not treat command dispatch, pane selection, adapter invocation, or a painted accent as proof that keyboard focus succeeded.

### Terminal realization

- A terminal focus request that arrives before its view is attached remains pending.
- The pending request is attempted when the terminal joins the intended window.
- Success means `window.makeFirstResponder(view)` succeeds and `window.firstResponder === view`.
- Only verified success publishes terminal keyboard ownership and the visual accent.
- A newer explicit focus revision, target removal, or window mismatch cancels the pending request.
- Remove duplicate blind next-run-loop claims when the lifecycle callback provides the realization point.

### Transient restoration

- Capture the exact restorable AppKit responder even when it is pane-owned.
- For a field editor, capture its owning control rather than the temporary `NSTextView`.
- On palette dismissal, try the still-valid captured responder first.
- If it is stale or rejects focus, fall back to the captured pane context.
- Do not add DOM focus bookkeeping. A clicked WebKit input already restores correctly when its pane owns focus.

## Verified defect ledger

### FOC-001 — Terminal ownership is published before AppKit accepts the responder

- Affected scenarios: PO-04, TC-01.
- Reproduction: Create a terminal split and inspect the focus and surface lifecycle traces.
- Expected: The new terminal becomes the window first responder before Ibudo publishes it as keyboard owner.
- Observed: Production traces publish terminal focus before the surface exists. The 2026-07-14 manual run happened to accept immediate typing, confirming the race is intermittent rather than universal.
- Evidence: `~/Library/Logs/Ibudo/runtime.trace.ndjson.1:6304-6325` and `:6707-6732`; focus publication precedes surface attachment. `FocusTransitionCoordinator.focusPane`, `RuntimeLaunchBootstrap`, `TerminalRuntimeRegistry`, and `GhosttyTerminalRuntimeAdapter` currently treat dispatch or detached `becomeFirstResponder()` as success.
- Corroborated cause: The focus result has no attachment/first-responder acceptance contract, and duplicate immediate/next-loop attempts race view installation.
- Smallest correction: Retain one pending terminal intent until attachment, verify `NSWindow.firstResponder`, then publish ownership.
- Affected seams: `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`, `Ibudo/RuntimeLaunchBootstrap.swift`, `Ibudo/TerminalRuntimeRegistry.swift`, `Ibudo/GhosttyTerminalRuntimeAdapter.swift`, and focused tests.
- Regression risks: A stale pending request stealing focus after the user selects another surface; a removed pane retaining an intent.
- Non-goals: Replacing Bonsplit, changing terminal rendering, changing split commands, or adding timers.

### FOC-002 — Tab surface replacement can erase terminal focus before realization

- Affected scenarios: PO-05, TC-02.
- Reproduction: Focus a terminal, cycle workspace tabs away and back, and inspect surface replacement traces.
- Expected: Returning to the tab realizes its remembered terminal as the actual responder without an unfocused gap.
- Observed: Production trace `~/Library/Logs/Ibudo/runtime.trace.ndjson.16:1890-2077` contains a roughly 5.48-second gap; `.9:1935-1991` contains a roughly 2-second recurrence. The 2026-07-14 manual run passed, confirming intermittent timing dependence.
- Corroborated cause: Selection requests focus synchronously while SwiftUI/Bonsplit replaces the surface; intermediate host inactive/active callbacks clear ownership before the terminal view is ready.
- Smallest correction: Let the same verified terminal intent span tab activation and consume it only after the replacement view is attached and accepted.
- Affected seams: Same terminal realization seams as FOC-001.
- Regression risks: An intermediate or stale surface consuming the intent.
- Non-goals: Workspace restoration redesign, tab persistence changes, or broad host lifecycle refactors.

### FOC-003 — Palette dismissal loses the browser address responder

- Affected scenarios: PA-02, OI-06.
- Reproduction: Click the browser address field, replace its text with a marker, open the palette, search for `browser pane`, dismiss with Escape, and type another marker.
- Expected: The second marker appends in the address field and the browser pane remains the selected context.
- Observed: The address value does not change; the webpage's DOM input becomes focused and receives the next marker.
- Evidence: Computer Use on `IbudoDebug` at 2026-07-14 15:57 local showed address value `https://example.com/ADDR_CLICK_A` unchanged after dismissal while AX reported the Wufoo DOM field as focused. The trace captured `NSTextView`/`WKWebView` transitions while the coordinator restored pane ownership rather than the address control.
- Corroborated cause: `isPaneOwnedTextInput` correctly excludes the browser address field from native-input ownership, but `FocusSnapshot` stores a responder only for native input or composer. The pane restore path therefore discards the address field editor's owning control and asks the browser pane to focus generically.
- Smallest correction: Preserve a pane-owned restorable responder target and try it before generic pane dispatch.
- Affected seams: `IbudoAppShell/Focus/FocusSnapshot.swift`, `IbudoAppShell/Focus/FocusTransitionCoordinator.swift`, and focused tests.
- Regression risks: Restoring a stale control after navigation or pane closure; bypassing a newer focus claim.
- Non-goals: DOM element identity tracking, WebKit autofocus suppression, browser navigation changes, or palette search performance.

## Implementation tasks

### FOCUS-T1 — Verified terminal responder handoff

- Defects: FOC-001, FOC-002.
- Acceptance: PO-04, PO-05, TC-01, TC-02, plus a five-second no-steal check.
- Non-goals: Browser, palette, composer, panel, SSH, or persistence changes except regression verification.

### FOCUS-T2 — Exact pane-owned responder restoration

- Defect: FOC-003.
- Acceptance: PA-02 and OI-06; terminal, composer, and clicked WebKit input palette restoration must remain working.
- Non-goals: WebKit DOM focus management, browser loading, or generalized focus architecture work.

## Scenario index

- PO-01: Click every pane header and verify visual and keyboard ownership.
- PO-02: Click every pane body and verify visual and keyboard ownership.
- PO-03: Move between splits with keyboard commands.
- PO-04: Create, move, resize, and delete splits.
- PO-05: Create, close, reorder, and cycle workspace tabs.
- PO-06: Close the focused pane.
- PO-07: Switch applications away and back.
- PO-08: Maximise and restore a pane.
- BR-01 through BR-10: Browser scenarios in their listed order below.
- PA-01 through PA-05: Palette scenarios in their listed order below.
- CO-01 through CO-08: Composer scenarios in their listed order below.
- OI-01 through OI-08: Other input surfaces in their listed order below.
- FP-01 through FP-04: File preview and panel scenarios in their listed order below.
- TC-01 through TC-09: Terminal and SSH contention scenarios in their listed order below.
- FR-01 through FR-07: Final restoration surfaces in their listed order below.

## Authoritative manual focus audit

Do not replace this matrix, omit scenarios because they appear repetitive, or expand it beyond the accepted specification.

### Pane ownership

- Click every pane header, then type or press appropriate navigation keys. The red accent and keyboard destination must identify the expected pane context.
- Repeat by clicking every pane body.
- Move between splits using keyboard commands. The destination pane must gain visual and keyboard ownership.
- Create, move, resize, and delete splits. The selected surviving pane must receive keyboard focus.
- Create, close, reorder, and cycle workspace tabs. Returning to a tab must restore its last keyboard-focused pane.
- Close the focused pane. Its intended successor must receive visual and keyboard focus.
- Switch away from Ibudo and return. The previous surface must regain focus without losing it to a delayed callback.
- Maximise a pane and restore the split layout. The intended pane must retain visual and keyboard focus.

### Browser

- Focus loaded webpage content, switch applications, and return. Arrow keys, Page Up, Page Down, Home, End, and Space must operate the webpage.
- Focus the address bar, switch away and return, then type. Text must remain in the address bar without fighting, resetting, or being redirected.
- Navigate to another URL and press Return. The requested site must load.
- Reload the Wufoo autofocus page while the browser owns focus. Its autofocus input may receive focus.
- Reload Wufoo, immediately focus a terminal or another native input, and wait five seconds. The website must not steal keyboard ownership or selected pane context.
- Focus another pane and scroll the browser using a mouse or trackpad. Scrolling must work without changing keyboard ownership or selected pane context.
- Create a new empty browser pane normally and through the palette. Its address input must receive keyboard focus while the red accent identifies the new browser pane.
- Create or restore a browser pane with loaded content. WebKit content must receive keyboard focus while the red accent identifies the browser pane.
- Close and reopen Ibudo with loaded browser content focused. The browser pane must regain visual ownership and navigation keys must reach WebKit.
- Close a loading browser pane. Focus must return to the appropriate surviving pane or transient input without delayed reclamation.

### Palette

- Open the palette from every focus-owning surface. Its search field must accept typing immediately.
- Dismiss it with Escape. The exact previous pane context and responder must return.
- Run a pane-creating command. The created pane must retain focus; the palette must not restore the old owner.
- Open the palette while the composer owns focus, send composer input to a terminal through it, and close it. The destination terminal, not the composer, must retain focus.
- Search for `browser pane`. The known slow-loading behavior must not cause unexpected focus changes.

### Composer

- Open the composer from terminal, SSH, browser, and file-preview panes. It must accept typing immediately.
- Close it without sending. The exact previous pane must regain focus.
- Open the palette over the composer, dismiss it, and verify that focus returns to the composer.
- Send composer text to a terminal. The terminal must gain visual and keyboard focus.
- Switch applications while the composer is open and return. The composer input must retain focus.
- Type rapidly. Characters must not be dropped, reordered, duplicated, reset, or fought by state updates.
- After sending input, focus the composer using the keyboard, then use the palette to close it. Focus must return to the terminal pane focused before entering the composer.
- Send composer text through the palette. The receiving terminal pane must gain and retain focus.

### Other input surfaces

For each surface:

1. Focus it.
2. Type a unique marker.
3. Switch applications and return.
4. Type another marker.
5. Open and dismiss the palette.
6. Confirm restoration of the exact pane context and responder.
7. Wait five seconds and confirm focus is not stolen.

Test:

- Terminal input.
- SSH terminal input.
- Files panel filter.
- Snippets panel filter.
- Git commit box.
- Browser address input.
- Browser webpage input.
- Composer input.

Do not submit the Git commit.

Do not connect to a test SSH host merely for focus verification.

### File preview and panels

- Focus a file-preview pane, open and close the composer, and confirm preview focus returns.
- Focus preview content, cycle workspace tabs away and back, and verify visual focus returns to that preview.
- Open and close Files, Snippets, Git, and SSH panels. Closing each must restore the exact previous pane or input.
- Change the selected file while another pane owns keyboard focus. Preview updates must not steal focus.
- Where typing is not meaningful for preview content, use its documented navigation behavior and responder evidence.

### Terminal and SSH contention

- With two terminal panes, click the second pane body and type. The first terminal must not steal focus back.
- Repeat after tab cycling.
- Repeat after split movement.
- Repeat after application switching.
- Repeat after pane restoration.
- Repeat terminal-to-SSH transitions.
- Repeat SSH-to-terminal transitions.
- Repeat SSH-to-SSH transitions.
- Create an SSH pane using `<leader> p m`. Opening and dismissing its configuration UI must restore the previous owner.

### Final restoration pass

Repeat applicable ownership checks across quit-and-relaunch restoration for:

- Terminal input.
- SSH terminal input.
- Loaded browser WebKit content.
- Browser address input.
- File preview.
- Composer input, if its open state is persisted by the specification.
- Each persistent panel input, if its state is persisted by the specification.

For every case, verify independently:

1. The red accent identifies the correct owning pane context.
2. The expected content, transient input, or overlay owns the keyboard.
3. Typing or navigation reaches the expected responder.
4. Neither ownership changes after five seconds.

Do not invent persistence requirements for transient surfaces.

After completing the baseline audit:

1. Give the @explorer confirmed and inconclusive failures with their evidence.
2. Investigate the source and runtime paths.
3. Reproduce or substantiate every proposed defect.
4. Separate shared infrastructure problems from distinct triggers.
5. Reject speculative, unsupported, or out-of-scope findings.
6. Produce a verified defect ledger.
7. Group related defects into coherent implementation tasks.
8. Keep unrelated defects in separate implementation tasks so each can receive its own fresh agent trio.

Each defect entry must contain:

- defect ID;
- affected scenario IDs;
- reproduction steps;
- expected behavior;
- observed behavior;
- runtime or responder evidence;
- corroborated cause;
- smallest plausible correction;
- affected files or seams;
- regression risks;
- explicit non-goals.

Each implementation task must have:

- a stable task ID;
- a coherent verified cause or tightly related cause group;
- a bounded set of defect IDs;
- explicit acceptance scenarios;
- explicit non-goals;
- its own fresh implementer, spec reviewer, and quality reviewer.

Do not combine unrelated problems merely to reduce the number of subagents.

If diagnostic instrumentation is required, keep it narrow and state which hypothesis it proves or disproves.
