# SSH image paste implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one. Do not commit.

**Goal:** Paste a PNG into a managed SSH terminal by uploading it privately and inserting its remote path into the originating terminal session.

**Architecture:** Capture only explicit user paste actions. A terminal-runtime coordinator owns ordered per-session uploads and paste delivery using the existing authenticated SSH connection. App composition records Activity/traces and projects window progress and native notifications into the existing UI.

**Tech stack:** Swift 6, AppKit/SwiftUI, Ghostty wrapper, OpenSSH, GRDB Activity storage, UserNotifications.

**Source spec:** User decisions in this chat, reflected in the contract below.

## Contract

- Cmd-V and menu Paste in a managed SSH profile terminal capture available PNG bytes unchanged, plus the originating pane and SSH process generation. No clipboard monitoring, conversions, Ctrl-V override, nested SSH/container support, or app-specific Codex/Claude integration.
- Preserve normal text paste, clipboard contents, host/leader keyboard routing, and OSC clipboard reads. Consume unsupported image paste with a clear failure where identifiable; no silent TIFF conversion. No remote write for ordinary text.
- Each invocation gets its own operation and unique `/tmp/ibudo-paste-YYYYMMDD-HHMMSS-<random>/image.png`. Directory 0700, file 0600. Timestamp uses the user's local timezone. Use a safe remote temporary-directory primitive, exact byte verification, and a bounded validated acknowledgement.
- Per-pane/session FIFO includes upload and delivery. Other panes may proceed independently. Capture bytes before asynchronous work. No deduplication or automatic retries. A failure advances the queue.
- Reuse owned authenticated SSH without fallback reauthentication. Do not bind eligibility to remote helper readiness/retry. Cancel active/queued work on original session close/replacement and recheck generation immediately before synchronous path paste. Never append Enter. Successful remote files survive pane/tab close. Clean only this operation's known partial files; ambiguous disconnect residue may remain.
- Window status bar left side shows spinner/running/queued counts next to Leader, across tab switches. No completion or persistent failure message there.
- One distinct native notification per failed paste. Success notification only when originating tab/window is not active/selected or the app is inactive, not on a mere pane switch. Permission requested contextually on first image paste, independently of upload. Denial never blocks paste; Activity remains the fallback.
- Notification click activates original window/workspace/tab/pane. Failure also reveals the operation in existing Activity history. Closed origin must not redirect paste; show retained details in an available window. Uploaded-but-not-pasted failure retains exact remote path with Copy action.
- One persisted Activity event per operation, updated through phases. Reuse existing Activity panel, add event reveal/expansion and typed Copy path support only. No parallel upload-history panel or new Settings UI. Keep exact copyable path distinct from truncated/redacted display text.
- Trace capture, queue wait, transfer, remote acknowledgement, delivery and terminal outcomes with operation/pane/session correlation, byte count, timings and diagnostic codes. Never record image bytes, secrets, or raw clipboard content.

## File paste extension (2026-10-12)

- Native clipboard file URLs take precedence over image thumbnails. Each explicit paste captures ordered regular-file metadata; plain text paths and URLs still use ordinary terminal paste. Folders, packages, symbolic links, missing files, and control characters in names are rejected as a whole batch.
- File batches require the existing remote helper. They reuse its streaming uploader, source validation, checksum acknowledgement, idle timeout, and keep-both collision policy. Raw PNG/TIFF paste retains its existing helper-independent behavior.
- One private generated temporary directory holds the batch. Originals and clipboard contents stay unchanged. Only a fully acknowledged batch inserts its space-separated shell-quoted paths into the original live session, without Enter.
- Partial failure or cancellation attempts cleanup of that exact directory. Cleanup failures are diagnosed; disconnected hosts can retain residue. Delivery failure after upload retains the files, with digest-validated Copy paths in Activity. Large or redacted lists fall back to Copy remote directory.
- Existing event names remain compatible. Activity and traces include content kind, file count, byte count, offered formats, conversion, and normalized error codes. Status says Pastes; notifications use Image, File, or Files as appropriate.
- Opt-in remote batch check: set `IBUDO_SSH_FILE_PASTE_ACCEPTANCE=1` and `IBUDO_SSH_FILE_PASTE_HELPER` to mini's installed helper absolute path, then run `swift test --no-parallel --filter SSHImagePasteMiniAcceptanceTests/testOwnedSSHFileBatchOnMini`. It checks hashes, permissions, duplicate names, and directory cleanup.

## Task 1: Terminal capture and transfer

Ownership: vendor AppTerminalView paste visibility; IbudoTerminalRuntime adapters, new cohesive image-paste contracts/coordinator/SSH transfer files, registry lifecycle seams; corresponding SwiftPM tests. Minimal supporting IbudoCore contracts only where dependency direction requires them.

Implement the event hook, managed-pane capture, FIFO coordinator, owned-session authorization, finite SSH command and verified reply, cancellation and final normal paste. Expose lifecycle observation suitable for Task 2 without coupling runtime to AppShell/Storage. Prefer existing SSH process adapter and pasteText. Do not change remote helper protocol. Add meaningful tests for binary preservation, event-only capture policy, ordering/concurrency, failure continuation, generation replacement/cancel, script byte count/permissions/partial cleanup and acknowledgement validation. Run focused SwiftPM tests and file-length lint.

## Task 2: Presentation, Activity and notifications

Execute as two sequential, independently reviewed slices: 2a extends existing Activity storage/presentation with exact-event reveal and retained-path copying; 2b composes the runtime observer, window progress, recording and native notifications. Use a fresh implementation worker for 2b after 2a clears both reviews.

Ownership: app composition and new image-paste presentation/notification/activity recorder files; existing AppShell status and Diagnostics Activity view/controller/model; small storage event lookup; focused tests and project membership.

Wire Task 1 into actual production runtime. Capture concrete origin NSWindow plus workspace/tab/pane IDs; use existing app-managed workspace/tab selection and pane keyboard focus. Observe window aggregate independent of selected tab. Record correlated traces and update one Activity event. Extend existing Activity controller/view to reveal exact operation by ID and Copy retained path. Add UserNotifications service, early delegate installation, contextual authorization and failure/success policy. Queue early notification responses until runtime exists. Preserve general Activity behavior, avoid unrelated UI/refactors. Test visibility distinctions, unique notifications, denial, origin navigation/closed-origin fallback, event updates/reveal/path integrity and status aggregation. Run focused component/pure tests and build IbudoDebug.

## Task 3: Acceptance and final verification

Ownership: focused acceptance tests/fixtures and necessary feature fixes, with orchestrator coordinating IbudoDebug UI and mini SSH evidence.

Prove managed SSH upload to mini with exact PNG bytes/modes, same-session target despite tab changes, path inserted without submission, repeated pastes, failure activity/notification and retained-path copy. Use IbudoDebug only for app UI; do not interact with the user's working Ibudo. Prefer automated OpenSSH fixture coverage for cancellation/no reauthentication and deterministic injected notification policies; actual native banner delivery depends on OS permission. Record actual evidence and gaps honestly.

## Review and verification gates

- Fresh implementation_worker per task, then independent spec_reviewer compliance, then quality_reviewer review. Resolve findings and re-review before advancing. Final independent full-diff review.
- No commits, pushes, PRs, merges, or production app replacement.
- Pure tests in SwiftPMTests target folders; Xcode runtime/UI tests in correct component/integration target with explicit membership where required. Regenerate after source additions.
- Use justfile shared DerivedData, serial Xcode testing and `-enableCodeCoverage NO`. Do not add reusable build artifacts under /private/tmp.
- Before completion run `swiftlint lint --no-cache --only-rule file_length` repository-wide successfully. Cohesive new files prevent growing capped files; no threshold changes or unrelated test refactors.
- Final checks: focused runtime/Activity/notification tests; debug build; actual image-paste UI/SSH evidence; git diff --check; file-length lint. Preserve successful feature files and remove only task-owned disposable acceptance artifacts.

## Replan conditions

If actual source no longer supports assumed ownership, adapt the smallest internal seam and retain observable behavior. If a server lacks required shell utilities, fail clearly without fallback auth or speculative remote installation. If runtime evidence contradicts the design, report the observation and repair before completion. Do not substitute keyboard-only text injection for actual paste semantics.

## Acceptance results — 2026-10-09

- Implemented on `main`, uncommitted. Temporary worktree removed. Each implementation slice passed independent specification and quality reviews; final full-diff quality review passed.
- Final combined SwiftPM selection: 113 passed, with the opt-in live SSH test skipped by default. The live SSH test separately passed against `mini`. App-owner component tests (11), Activity panel tests (12), lifecycle tests (7), Debug build, `git diff --check`, and repository-wide file-length lint passed (warnings only).
- Actual IbudoDebug interaction against the saved `mini` profile confirmed Cmd-V, Edit > Paste, unchanged text paste, clipboard preservation, and paths inserted without Enter. Two successive 21 MB PNG pastes completed in FIFO order in the originating pane after switching tabs. Progress remained visible in the other tab and cleared after completion.
- All five live PNG uploads matched the source SHA-256 exactly, with directory mode 0700 and file mode 0600. Files still existed after both test panes were closed. Only those known test files were then removed; the disposable clipboard fixture was also removed.
- Two unsupported-image pastes produced separate readable Activity failures. macOS logs confirmed separate banners for both background successes and both failures. Native notification click-through and uploaded-but-not-pasted Copy path were covered by automated tests, not manually exercised.
- Existing broader SSH coverage still has two failing `diagnosticCount == 0` assertions in `authenticationWaitDoesNotPublishProbeOrFailure`; the unchanged authentication-wait path emits a started diagnostic. This is outside the image-paste change.
- The live cancellation test establishes prompt client cancellation and subsequent owned-connection reuse; it does not prove that the remote sleep had started before cancellation.
- Local verification logs are retained under `.build/image-paste-*.log`, `.build/activity-task2-*.log`, and `.build/image-paste-acceptance-evidence/`.
