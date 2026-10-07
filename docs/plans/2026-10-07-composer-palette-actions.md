# Composer palette actions implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Copy or clear the current tab's composer and open or delete individual comments through the palette without opening the composer drawer.

**Architecture:** Reuse tab-owned composer state, existing formatted copy, source-opening helpers, action dispatch, and palette secondary actions. Add comment rows to the immediate in-memory palette sources. Reuse existing trace/activity infrastructure.

**Tech Stack:** Swift, SwiftUI/AppKit, SwiftPM, XCTest, XcodeGen.

**Source Spec:** Approved conversation contract: Copy Composer, Clear Composer, Delete Comment, and Open Source.

## Task 1: Composer actions and comment rows

**Ownership:** One implementation worker owns changes to composer action descriptors/handlers, palette source assembly, source-opening integration, trace/activity reporting, and directly related tests/project membership. The orchestrator owns this plan and runtime verification. Reviewers are read-only.

**Current evidence:** Copy already requires author content and renders body plus every formatted comment without modifying the draft. Its descriptor is composer-scoped, and palette context filtering hides it outside composer focus. Comment mutations already target a workspace tab without showing the drawer. Snippet palette rows demonstrate primary and secondary actions. The palette currently closes before dispatch.

**Contract:**

- Expose Copy Composer and Clear Composer from any pane in the captured workspace tab only when its draft contains body text or comments. Preserve copy formatting and non-mutating behavior. Clear removes body and all comments. Keep existing IDs and bindings compatible.
- Add individual comment rows under Composer using comment text as the title and file/range as the subtitle. Search matches comment text and location. Do not change unrelated palette grouping/ranking.
- Refresh an open palette when its captured tab's draft/comments change, including comments arriving from Neovim and Copy/Clear visibility when content becomes empty. Reuse existing observation/refresh behavior and preserve selection/action-list identity safeguards. Verify arrival, removal, and content-empty transitions without typing a new query.
- Return on a comment runs Open Source. Its action menu exposes Delete Comment. Source opening uses existing local, diff, and remote routing; unavailable source opening must not prevent deletion. Deletion removes exactly the identified comment.
- Bind rows and execution to the captured tab and stable comment ID. Revalidate on dispatch; removed comments, closed tabs, and unavailable sources must not mutate another tab, open a wrong source, or report false success. Keep destructive behavior consistent with existing composer actions; no new confirmation workflow is requested.
- Copy, clear, and deletion must not reveal or focus the composer. Open Source may focus its destination. Preserve normal palette close/focus behavior.
- No individual-copy, comments-only copy, comment editing, new send behavior, or extra browsing mode.
- Record necessary traces and user activity for the four action outcomes using existing conventions. Include bounded action/result/count/source-kind information and correlation where available. Never include clipboard text, draft/comment content, raw search queries, or sensitive source/remote details. Do not emit activity per search/keystroke or duplicate existing action events.

**Verification:**

- Add meaningful regressions for hidden-drawer copy/clear visibility with empty, whitespace-only, body-only, and comment-only drafts; copy unchanged; clear/delete tab isolation; comment matching and action payloads; missing/stale comments/tabs; unavailable remote open with deletion available; source route results; trace/activity success/failure and content redaction.
- Run relevant SwiftPM suites with coverage disabled. Keep pure tests in SwiftPM. Run focused component/hosted tests only where app runtime behavior requires them, with shared DerivedData, serial execution, and `-enableCodeCoverage NO` via the existing recipes.
- Update membership as needed and run `just generate` for new source files. Build IbudoDebug. Run repository-wide `swiftlint lint --no-cache --only-rule file_length` and `git diff --check`. Zero file-length errors required; no threshold/exclusion changes or unrelated test edits.
- Complete independent spec compliance review, then quality review; fix findings and repeat affected checks. Finish with an independent review of the combined change.
- In IbudoDebug only, verify populated/empty palette behavior with the drawer closed, formatted copy preserving the draft, deletion/clear, source opening, and emitted traces/activity. Preserve existing sessions; create and remove only task-owned fixtures. User manual acceptance remains separate.

**Constraints:** Keep changes in the feature branch in the current checkout. No shipping-app interaction. No unrelated refactors. Report real blockers rather than weakening checks. Merging requires a separate request.

**Replan if:** Existing source-opening helpers cannot return truthful dispatch outcomes without a broader redesign, or unrelated pre-existing test/file-length failures prevent required verification.

## Status

- Implementation: complete on `feat/composer-palette-actions`.
- Spec review: passed. Plan review added live draft invalidation before completion.
- Quality review and independent final review: passed, no shipping-blocking findings. A suspected observer attachment race was not reproduced: initial-open, reopen, and captured-tab-switch mutations pass without additional production refreshes.
- Focused automated verification: 18 SwiftPM composer tests and 23 component/runtime tests passed, including local summary, remote comment, diff comment, and five new palette runtime tests. The availability regression failed against the original behavior before passing with the change.
- Build and repository checks: IbudoDebug build passed; repository-wide file_length passed with 67 warnings and zero serious violations; `git diff --check` passed.
- Live IbudoDebug verification: empty draft hides Copy/Clear; Neovim comment arrival refreshes the already-open palette without typing; comment rows appear under Composer; copy preserves body/comments and existing formatting; Return opens the local source with its comment marker; Cmd+K deletion removes the selected comment; Clear removes body and comments and hides the commands. Action execution leaves the composer drawer closed. Remote/diff routing was verified by automated tests rather than live remote interaction.
- Live reporting: six tested action dispatches produced six correlated activity records with bounded count/source-kind trace metadata and no fixture text or source paths. Test-owned Neovim and workspace tab were removed; original Debug tabs preserved. Evidence and test logs: `~/Library/Logs/Ibudo-Diagnosis/2026-10-07/composer-palette/`.
- Broader verification limitation: the 528-test command suite reports 18 issues in five file-preview/file-tree schema, remote-root availability, and Ghostty-import audit tests outside this change. Those paths are unchanged; a clean-baseline execution was not performed, so overall suite health remains unresolved. These failures were not modified or suppressed.
