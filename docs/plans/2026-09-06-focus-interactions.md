# Focus Interactions Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make keyboard delivery follow the intended owner across panes, transient surfaces, and native/WebKit boundaries.

**Architecture:** Retain the existing separation between selected pane, keyboard owner, and command target. Repair authorization, completion, and restoration at their existing boundaries; preserve captured child editors where possible.

**Tech Stack:** Swift, AppKit, SwiftUI, WKWebView, TypeScript, Bonsplit.

**Source Spec:** The focus review and the user's authorization to implement all findings in this conversation.

## 1. Focus authorization and completion

Own the focus coordinator, runtime composition, browser bridge/runtime, Bonsplit focus scheduling, diagnostics, and related tests. Restore browser content through its authorized focus path and verify actual first-responder ownership. Protect browser address editing only for the requested browser. Track pending browser requests with cancellation and intended-window eligibility. Reject obsolete scheduled Bonsplit requests. Preserve a legitimate clicked child before falling back to a pane anchor. Report absent or mismatched actual focus accurately.

Preserve terminal focus eligibility, selected-pane semantics, captured native field editors, and Changes comment caret/draft restoration. Use focused coordinator, browser runtime, and Bonsplit tests. Source-only scheduling/click concerns require regression evidence before changing their behavior.

## 2. Composer and sidebar ownership

Own composer shortcut routing, native composer key handling, sidebar close restoration, and related tests. Ensure Escape and Command-Return produce their intended composer actions rather than being swallowed. Respect marked-text composition. Closing the sidebar must preserve a newer composer/palette owner and restore the current pane when sidebar focus actually needs restoration.

Verify focused shortcut, command-routing, composer, and sidebar tests; live-test composer draft preservation through palette dismissal and sidebar close.

## 3. Changes search and keyboard traversal

Own the Changes tree adapter and tests, PR form traversal, and chip suggestion controls. Preserve the Files query across temporary palette focus; a query with no matches must show an empty result. Make all enabled PR fields reachable by keyboard and let arrow keys select chip suggestions. Preserve explicit search clearing, chip acceptance/cancellation, and native text editing.

Use renderer tests and focused AppKit control tests. Verify query retention and keyboard traversal in IbudoDebug where the relevant UI can be opened without submitting external actions.

## 4. Review and integration evidence

Perform independent specification and quality reviews of each slice. Run relevant SwiftPM tests, serial Xcode tests with code coverage disabled and the shared DerivedData path, renderer checks, repository SwiftLint file_length, and git diff --check. Regenerate the Xcode project if membership changes.

Build IbudoDebug and repeat browser DOM/address transitions, browser-to-browser switching, sidebar close with composer focused, composer shortcuts, Changes search and comment restoration, preview restoration, and terminal/pane switching. Use harmless disposable drafts and local browser content. Record precise limits for UI paths that cannot be exercised.

No commits or release-app interaction. Replan if a fix requires replacing the focus model or altering unrelated product behavior.
