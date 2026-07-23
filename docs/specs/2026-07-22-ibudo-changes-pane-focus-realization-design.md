# Changes Pane Focus Realization Design

Date: 2026-07-22

Applies to: `git-changes.05: Changes Pane`

Status: Approved design direction; implementation pending

## Decision Summary

Changes will use the browser pane's separation between focus intent and focus
realization.

`FocusTransitionCoordinator` is the sole authority for claiming pane focus. The
Changes runtime may realize an authorized focus target in WebKit, but that
realization must not re-enter the coordinator or create another pane-focus
claim.

Changes focus is complete only when the runtime verifies that its `WKWebView`,
or a descendant responder inside that WebView, is the window's first responder.
Until then, the coordinator retains a pending focus intent. Realization is
retried only when an authorized target becomes realizable, not on every SwiftUI
update.

## Goal

Remove the visible focus twitch from the Changes pane while preserving native
focus authority, WebKit control focus, delayed attachment handling, and the
existing Changes interaction boundary.

## Observed Failure

The supplied recording shows the Changes pane focus accent repeatedly dropping
and returning while controls inside the pane are used.

The runtime trace confirms a focus-claim storm rather than a renderer reload:

- the initial pane focus reached revision 9 at `18:54:04.076`;
- renderer attachment and update produced revisions 10 and 11;
- one interaction beginning at `18:54:08.844` produced revisions 13, 14, and 15
  within 43 milliseconds; and
- later interactions repeated the same three-revision pattern.

No renderer reopen, release, or recovery occurred during those interaction
bursts.

## Root Cause

One Changes interaction can currently reach pane focus through three paths:

1. Bonsplit's `PaneInteractionFocusBridge` requests pane focus.
2. `DiffRendererHostContainerView.hitTest` invokes `claimPaneFocus`.
3. `DiffRendererNativeHost.updateNSView` invokes `focusRuntime()` whenever the
   pane is visible and marked keyboard-focused.

`DiffRendererRuntimeHandle.focus()` then calls the pane-focus claim before
attempting WebKit focus. This re-enters `FocusTransitionCoordinator` even when
the coordinator has already selected and authorized the pane. Because
`updateNSView` runs for unrelated SwiftUI and Changes projection updates, focus
is repeatedly claimed and realized.

The coordinator cannot currently close this loop for Changes. Its realization
check verifies terminal runtimes, but treats other pane kinds as realized
without inspecting their AppKit first responder. The coordinator therefore
publishes native focus state without evidence that the Changes WebView accepted
focus.

## Existing Contracts To Preserve

### Browser pane

The browser pane separates an authorized focus request from WebKit realization.
It retains a pending request while the WebView is unattached, retries when
hosting becomes available, and verifies `window.firstResponder` after the focus
attempt. It also distinguishes focus inside browser content from focus in the
native address field.

### File pane

The file pane uses native AppKit responders. A text preview is a pane-owned
`NSTextView`, so the normal responder chain and the coordinator's responder
capture restore the exact focused control without a runtime repeatedly
reclaiming pane focus.

### Changes WebView

`DiffRendererWebView.focus()` already considers focus realized when either the
WebView itself or one of its descendant responders is first responder. That
rule must remain: a focused search field, button, tree control, or other DOM
control is valid Changes focus and must not be replaced by focus on the WebView
root.

## Focus Model

Changes focus has two distinct phases:

```text
pane-focus intent
  coordinator selects the pane and records a focus revision
        |
        v
authorized WebKit realization
  Changes runtime attempts AppKit/WebKit focus without claiming the pane
        |
        v
verified realization
  WKWebView or a descendant is the window first responder
```

Only the coordinator may perform the first phase. The Changes runtime owns the
attempt and evidence for the second and third phases.

## Design

### 1. Keep one pane-focus authority

Every Changes focus request must resolve through
`FocusTransitionCoordinator.focusPane`. Renderer code must not create a second
focus revision while fulfilling an already-authorized request.

The Changes interaction adapter may ask the coordinator to focus the pane. If
the pane already owns keyboard focus, it returns authorization without calling
the coordinator again. This keeps the current event-delivery protection in
`DiffRendererHostContainerView` while making overlapping Bonsplit and renderer
interaction paths semantically idempotent.

An interaction that transfers focus into Changes creates one coordinator
revision. An interaction inside an already-focused Changes pane creates no new
focus revision.

### 2. Separate request from realization

`DiffRendererRuntimeHandle.focus()` must be split into two responsibilities:

- request or authorize pane focus through the coordinator-facing adapter; and
- realize an already-authorized Changes focus target in WebKit.

The realization operation calls the renderer session or WebView only. It must
not invoke `claimPaneFocus`, `focusPane`, or another coordinator entry point.

`DiffRuntimeCoordinator` must expose the Changes runtime's realization outcome
to the focus composition so that nonterminal focus is not assumed merely from
pane selection.

### 3. Make host realization edge-triggered

`DiffRendererNativeHost.updateNSView` must not invoke focus realization on every
update while `isVisible && isKeyboardFocused` remains true.

It attempts realization only when:

- keyboard focus changes from `false` to `true`; or
- an authorized pending target becomes attached to the intended window.

Changes projection changes, delivery acknowledgements, file loading, selection
reconciliation, filtering, action state, and other native view updates must not
trigger focus realization by themselves.

### 4. Verify realization before completing focus

After an authorized attempt, `DiffRendererWebView.focus()` reports one of these
semantic outcomes:

- realized: the WebView or one of its descendants is first responder in the
  intended window;
- pending: the runtime is not yet attached or otherwise cannot attempt focus;
  or
- rejected: the intended target or authorization is no longer valid.

The coordinator calls `realizePendingPaneFocus` only after the Changes runtime
reports verified realization. Selecting the pane, dispatching an attempt, or
setting a SwiftUI focus flag is not sufficient evidence.

### 5. Retain and cancel pending intent explicitly

An authorized Changes focus target remains pending when the WebView is not yet
attached. Attachment or focus-authorization changes may retry that target once
it becomes realizable.

The pending target carries enough identity to reject stale work, including the
pane, focus revision, and intended window. It is cancelled when:

- a newer focus revision wins;
- the pane becomes hidden;
- the pane is removed or its runtime is released; or
- the runtime attaches to a different window than the intended target.

A cancelled or superseded target must never reclaim focus later.

### 6. Preserve descendant focus

Before moving focus, the runtime checks whether the current first responder is
the Changes WebView or a descendant of it. If so, realization is already
complete and no AppKit focus operation occurs.

This applies to DOM search inputs, buttons, tree controls, diff controls, and
future focusable descendants. Native projection updates must not move focus
from such a control to the WebView root.

## Required Interaction Flows

### Focus enters Changes through a click

1. The interaction boundary requests pane focus.
2. The coordinator records one focus revision and authorizes the pane.
3. The Changes runtime attempts WebKit focus without re-entering the
   coordinator.
4. The runtime verifies the first responder.
5. The coordinator completes the pending transition only after verification.
6. The original mouse event continues to the intended WebKit control.

If Bonsplit and the renderer observe the same mouse-down, the second path sees
that the pane already owns focus and does not create another revision.

### Changes is focused before its WebView attaches

1. The coordinator records and retains the authorized target.
2. The runtime reports pending because it is unattached.
3. Attachment to the intended window triggers one realization attempt.
4. Verified first-responder ownership completes the transition.

No timer, polling loop, or SwiftUI update retry is used.

### A control is used inside focused Changes

The pane is already the keyboard owner, so no coordinator claim occurs. If the
clicked or keyboard-selected DOM control becomes first responder, descendant
focus satisfies realization. Subsequent native projection updates leave it
unchanged.

### Focus moves away before attachment

The newer focus revision cancels the pending Changes target. Later Changes
attachment cannot focus its WebView or change the active pane.

## Failure Handling

- An unattached runtime remains pending without manufacturing realization.
- A window mismatch rejects the attempt and prevents cross-window focus theft.
- A hidden or removed pane clears its pending target.
- A failed focus attempt leaves realization unconfirmed and emits bounded focus
  diagnostics; it does not start a timed retry loop.
- A rejected pane-focus claim continues to prevent the renderer interaction
  from bypassing native focus authority.

## Diagnostics

Focus traces must distinguish:

- pane-focus intent and its revision;
- Changes realization attempt and trigger;
- pending reason;
- verified first-responder realization;
- cancellation or supersession; and
- rejected stale or wrong-window attempts.

The expected trace for an initial click is one focus revision followed by one
verified realization. Further clicks inside the focused Changes pane and
ordinary projection updates must produce no additional focus revisions.

## Verification

Automated coverage must prove:

- one click that transfers focus into Changes creates exactly one coordinator
  revision;
- a click inside an already-focused Changes pane creates no new revision;
- overlapping Bonsplit and renderer interaction paths remain idempotent;
- unrelated `updateNSView` and Changes projection updates do not refocus the
  renderer;
- an authorized unattached target remains pending and realizes exactly once on
  attachment;
- a newer focus revision prevents a stale pending Changes target from
  reclaiming focus;
- hiding, removing, or releasing the pane cancels pending realization;
- wrong-window attachment cannot realize the target;
- a focused DOM input or control survives native state updates;
- descendant first responders count as realized without focusing the WebView
  root; and
- rejected focus claims do not deliver an unauthorized renderer interaction.

Coverage belongs at the existing boundaries:

- runtime-handle tests for authorization, pending state, attachment, and
  cancellation;
- native-host tests for edge-triggered realization and interaction deduplication;
- WebView policy tests for verified root and descendant first responders; and
- focus-coordinator integration coverage for revision counts and stale-target
  rejection.

Real IbudoDebug verification must reproduce the supplied interaction sequence:

1. focus a terminal pane;
2. open or focus the Changes pane;
3. expand and collapse files;
4. select files and use Changes controls, including a focusable DOM input; and
5. trigger native Changes projection updates while that DOM control is focused.

The focus accent must remain stable, controls must receive their original
events, DOM focus must survive, and the runtime trace must match the revision
and realization invariants above. Verification must use the canonical
`just build-debug-app` output.

## Exclusions

- Debouncing focus claims.
- Adding delays, timers, polling, or retry backoff.
- CSS or JavaScript focus patches.
- Treating SwiftUI focus state as proof of AppKit realization.
- Refocusing the WebView for ordinary renderer or projection updates.
- Moving pane-focus authority into WebKit.
- Changing browser, terminal, or file-pane focus behavior.
- A broad Bonsplit or focus-system rewrite.
- Changes-pane visual or interaction redesign.

## Acceptance

The work is complete when Changes has one coordinator-owned focus claim,
evidence-based WebKit realization, edge-triggered attachment retry, and stable
descendant DOM focus; all focused automated coverage passes; and the rebuilt
IbudoDebug app reproduces the recorded interaction sequence without focus
twitching or redundant focus revisions.
