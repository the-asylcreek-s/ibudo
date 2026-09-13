# Remote file tree and preview implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Browse the focused SSH pane's authenticated remote context and open captured read-only remote previews.

**Architecture:** Reuse the Files panel and preview presentation while retaining typed remote provenance. Route remote reads through the completed SSH filesystem capability; local services, watchers, search indexes, native openers, and composer file selection remain local.

**Tech stack:** Swift, SwiftUI/AppKit, SwiftPM, XCTest, authenticated `ibudo-remote` RPC.

**Source spec:** `docs/specs/2026-06-02-ibudo-task-catalog.md`, `file-preview.06`; ADRs 9, 32 with its superseding decisions, and 33.

## Ownership and sequence

1. Evolve the file location and persistence contracts in IbudoCore and their pane consumers. Preserve decoding of existing local previews. Capture remote path/root, source pane, and immutable launch provenance; keep live capability and tool authority distinct from durable restore data.
2. Connect Files runtime loading and actions to `TerminalRuntimeRegistry.readRemoteFiles`. Sidebar context uses the existing resolved nvim, tmux, and trusted shell precedence. Validate the full context across awaits and clear state on identity changes, including changes away and back. Never treat requested cwd as authenticated authority.
3. Connect captured previews to remote reads and lifecycle invalidation. Opening a preview changes focus, so its authorization must explicitly bind the captured location and owning SSH connection. Preserve the existing stricter focused-sidebar read contract. A captured preview never adopts a different remote location; unavailable ownership produces a recoverable state.
4. Adapt AppShell presentation and action availability. Show loading, read failure, unavailable, binary metadata, and oversized states. Offer only supported remote actions. Remote text must not enable local Markdown file access, local native previews, composer chips, or local file operations.
5. Verify contracts, runtime composition, presentation, persistence, and local isolation. Independently review spec compliance, then correctness. Fix blockers and rerun affected checks.

The implementation worker owns production code and focused tests. The orchestrator owns this plan, independent verification, and completion evidence. Generated project membership follows `project.yml`.

## Boundaries

- No remote writes, filesystem watching, remote Git, or remote content index.
- No remote Neovim-to-Ibudo file routing or composer selection chips.
- No changes to SSH authentication or saved credentials.
- No commits or publication without a user request.
- Preserve local file behavior and legacy persisted data.
- Remote paths and remote identity metadata must not leak into existing local diagnostics.

## Required evidence

- Focused SwiftPM tests for remote location identity, persistence decoding, and SSH read authorization, with `swift test --no-parallel --disable-code-coverage --filter ...` using actual added suite names.
- Focused Xcode runtime and presentation tests through `just focused-test`, using the existing serial schemes, shared DerivedData, and `-enableCodeCoverage NO`.
- Controlled delayed results covering focus, helper, connection, root, launch, and tool changes; captured preview provenance remains unchanged.
- Restore cases with no registrations, missing profile or unavailable owner, and fresh trusted shell context.
- Local loader/watch/index/opener spies prove remote paths do not reach local services. Remote menu and command availability agree.
- A built IbudoDebug check of the rendered Files panel and remote preview where a usable authenticated SSH context is available. Report actual runtime coverage separately from automated model assertions.
- `just generate` after source membership changes, repository `swiftlint lint --no-cache --only-rule file_length`, and tracked/untracked whitespace checks.

Reconsider the implementation shape if satisfying captured preview focus requires removing sidebar identity validation, or if remote paths must be represented as local locations. Split only at cohesive ownership boundaries when file length requires it.
