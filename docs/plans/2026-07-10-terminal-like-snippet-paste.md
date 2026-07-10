# Terminal-Like Snippet Paste Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Allow palette and panel snippet actions to paste into local and SSH terminal panes.

**Architecture:** Preserve the existing action-context target and terminal runtime delivery path. Widen only the snippet handler's pane-kind eligibility from local terminal to terminal-like.

**Tech Stack:** Swift, Swift Testing, SwiftPM

**Source Spec:** `docs/specs/2026-07-10-terminal-like-snippet-paste-design.md`

---

### Task 1: Admit terminal-like snippet targets

**Files / Ownership:**

- Modify: `IbudoCommands/Snippets/SnippetActionHandlers.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/SnippetActionSwiftPMTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSnippetsTests.swift`

**Contract Delta:**

- Accept `.terminal` and `.sshTerminal` command-delivery targets.
- Preserve the existing target selection and `pasteSnippet` delivery closure.
- Reject missing and non-terminal targets with terminal-like wording.
- Do not change composer, focus routing, target memory, or runtime delivery.

**Required Evidence:**

- Before implementation, the focused SSH availability/dispatch test fails.
- After implementation, run `swift test --filter IbudoCommandsSwiftPMTests.SnippetActionSwiftPMTests` with `-enableCodeCoverage NO` where supported by the repository command path.
- Inspect the final diff for changes outside the owned source/test files and these planning artifacts.

**Replan If:**

- `TerminalRuntimeRegistry.pasteText(_:to:)` rejects running SSH panes, or SSH is not represented by `PaneContentKind.isTerminalLike`.
