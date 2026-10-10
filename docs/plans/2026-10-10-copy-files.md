# Copy files implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Extend the existing picker to copy files from This Mac or an active managed SSH session to This Mac or an active managed SSH session.

**Architecture:** Keep the compact two-pane picker and the owned SSH connection machinery. Add a bounded remote reader and local destination writer, and relay remote-to-remote bytes through Ibudo without saving an intermediate local file. Capture source and destination independently for each batch.

**Tech stack:** Swift, SwiftUI/AppKit, Go remote helper, existing SSH streaming process transport.

**Source spec:** Approved conversation proposal: Copy files with Source/Destination dropdowns, Copy/Copy more actions, unchanged originals, existing filters, collision options, progress, Activity, notifications and traces.

## Boundaries

- Required routes: local to SSH, SSH to local, SSH to SSH. Local-to-local is not required; disable it with a concise explanation rather than inventing another implementation.
- Regular files only; folders remain navigation-only. Preserve current symlink selection policy. No recursion, move/delete, direct server-to-server authentication, resume, or whole-file memory/disk staging.
- Retain the established local-to-SSH default, represented managed profile/path entry point, Gruvbox styling, aligned boxes, Dot/Noise controls, compact outcome counts, refresh after success, Copy more reset, and conditional retry.
- Freeze both endpoint identities and source metadata for the batch. Reject stale sessions and changed sources. Source endpoint changes clear selections and anchors; destination changes do not discard source selection. Out-of-order listings must not overwrite newer endpoint state.
- Same source/destination file must never be replaced by itself. Detect the same captured endpoint/path, and use filesystem identity checks where both files can be identified on one host. Safe Keep both and Skip remain valid. Copies between folders on the same SSH endpoint should work.
- Destination uses an owner-only partial in the destination directory, checksum validation, and atomic publication. Keep both, Skip, Replace preserve current semantics. Clean only the current operation's partial on known cancellation/failure. Preserve explicit unconfirmed status after ambiguous remote commit; never blindly retry it.
- Keep source filenames/paths as data, not shell syntax. Bound frames and payload buffers. Preserve existing PNG paste behavior.
- Reuse existing diagnostic redaction and typed provenance. Record both endpoint kinds, SSH pane/profile identity when applicable, paths in existing redacted Activity metadata, byte counts and outcome. Foreground success suppression and per-attempt notifications remain; historical upload notifications and Activity paths must still work.

## Task 1: Bounded transfer runtime

Ownership: modify/create Core SSH transfer contracts; TerminalRuntime SSH source/transfer/session code; remote helper command/protocol code; matching Go and SwiftPM tests; generated helper bundles. Do not change picker UI or Activity yet.

- Reuse existing binary `fs.read` RPC through captured-session authorization: 64 KiB maximum reads, offset, expected revision, strict base64 response validation. Pin source revision at capture, validate it for every read and once more before publication. Do not reuse the focused preview loader or its complete-file cache. This avoids a new streaming command and its stdout exit handshake.
- Extend the existing writer to accept validated local or remote sources without duplicating the upload protocol. Implement local atomic publication with equivalent collision handling. Relay remote source to remote writer in bounded chunks with backpressure, validating both captured sessions; a failed source must prevent destination commit.
- Expose a small typed endpoint/source API usable by the picker. Existing upload APIs may delegate or remain compatible; avoid broad renaming for its own sake.
- Test empty/binary/Unicode files, malformed/short source reads, changed source, checksum mismatch, collision cases, cancellation, stale source/destination, same-file refusal, and remote commit uncertainty. Assert bounded reads and no intermediate local file.
- Run focused SwiftPM transfer tests and verify existing helper bundles. If Go changes are necessary, run focused Go tests/race tests and sync bundles. Preserve upload regressions.

## Task 2: Source/destination picker and production wiring

Ownership: AppShell Upload models/views; Ibudo Upload coordinator/composition; commands/menu/file-panel labels; picker component tests and project membership.

- Both panes get an endpoint dropdown, This Mac plus current managed SSH sessions. Left selects source files; right selects a destination folder with read-only file rows. Rename visible title/actions to Copy files, Copy, Copy more, and direction-aware counts/status.
- Model endpoint identity explicitly. Prefer a cohesive browsing-state owner shared by both panes over multiplying local/remote conditionals. Preserve independent filters, expanded folders, selection behavior, viewport fix and reset semantics.
- Coordinator captures each endpoint separately and wires task 1 runtime. Source captures cannot be overwritten by destination browsing. Keep managed-header entry point defaulting local source and represented SSH destination/path.
- Extend observations with source and destination provenance for task 3. At least one endpoint must be SSH. Freeze both endpoints through retries and retain result ownership across Copy more.
- Tests cover all three directions, endpoint changes and stale async completions, copy-more source recapture, filtered selection, destination refresh, local-local disabled, two remote sessions, same-host paths, and hosted aligned/nonblank viewport behavior.
- Update explicit component source/test membership, generate project, run focused component checks and Debug build.

## Task 3: Activity, notifications and final acceptance

Ownership: Upload Activity owner, notification service, retained destination path presentation and allowlists, diagnostics/component tests. Root owns runtime acceptance and this plan's evidence.

- Use direction-neutral copy wording and identify both endpoints. Local destination paths must not be labelled remote. Preserve existing saved upload events/notification response routing, redaction, distinct attempts, immutable old batches, retry/unconfirmed behavior and image-paste notifications.
- Add focused tests for all three routes, diagnostic metadata, local/remote retained path behavior, and historical upload response routing.
- Final review against the full spec and production diff. Run focused SwiftPM/component tests, Debug build, helper verification, mandatory repository file_length and diff checks.
- Exercise real helper transfers against the authorized mini host using disposable fixtures and original-source checksums. Cover download and SSH relay, cancellation and collisions where practical. Inspect rendered production picker and diagnostics with hosted tests and IbudoDebug when available; distinguish automated rendering from manual user acceptance.

## Local execution rules

- Work in current checkout/branch, no worktree, no commits or pushes for this upgrade unless separately requested. Preserve checkpoint 5232765.
- Implementers are sequential; each task receives spec review then quality review. Do not overlap Xcode builds.
- Swift/Xcode run unrestricted with shared DerivedData from justfile, serial tests and -enableCodeCoverage NO. Pure module tests go in SwiftPMTests. Component tests use just focused-test or shared build/test-without-building commands.
- Run just generate after source membership changes. Run swiftlint lint --no-cache --only-rule file_length repository-wide; zero errors required. Split only along cohesive ownership when needed, no suppressions or unrelated cleanup.
- Use ignored .build for evidence; no large /private/tmp build artifacts. Remove owned acceptance fixtures only.
- Replan if bounded remote reads cannot reuse the current process lifecycle, both endpoints cannot be pinned safely, or destination publication cannot preserve collision/source safety. Resolve internal API choices within this approved contract.

## Execution evidence

- Task 1 implemented with existing revision-pinned filesystem RPC, so no Go or helper protocol change was needed. Added typed copy sources/destinations, bounded reader pump, captured local destination and atomic local writer. Retained the existing upload API.
- Task 1 spec and quality reviews passed. Review caught profile-ID equivalence across edited profiles; host comparison now uses captured connection/address/port, with a regression. Unknown aliases of the same machine are not resolved by a new identity service.
- Focused runtime tests passed: 14 XCTest and 14 Swift Testing tests, including distinct captured-session relay success and independent source/destination invalidation. `.build/copy-runtime-tests.log`. File-length check passed with 67 warnings and zero errors; helper bundle verification and project generation passed.
- Existing swift-format configuration is incompatible with the installed formatter's `orderedImports.shouldGroupImports` requirement. The configuration was left unchanged.
- Live runtime acceptance passed through the production registry APIs and real helper on mini: local upload, download, relay through two independent owned SSH connections, Keep both/Skip/Replace on both local and remote destinations, empty-file download, cancellation cleanup and source-integrity hashes. One opt-in XCTest passed in 9.204 seconds; `.build/copy-mini-acceptance.log`. Both connections targeted mini with different fixture directories, not two physical servers. Confirmed UUID-named local/remote fixtures were removed.
- Task 2 spec and quality reviews passed. Source/destination browsers retain independent captured sessions, stale completion guards and immutable batch provenance. All 30 focused component tests passed, including all routes, retries, endpoint switching, Copy more and the scrolled viewport regression. Debug build passed; repository file-length lint reported 67 warnings and zero errors. Logs: `.build/copy-picker-component.log`, `.build/copy-picker-debug-build.log`, `.build/copy-picker-file-length.log`.
- Inspected the production picker rendered by the hosted view test: `.build/copy-picker-modal.png`. Native interaction was subsequently blocked because the Mac was locked. Component route tests mock transfer callbacks; live mini acceptance separately exercises the production registry and transport, not the complete native picker workflow.
- Task 3 spec review passed. Activity and traces now include both frozen endpoints with redacted labels and paths. New retained destination paths carry local/managed-SSH provenance; legacy upload events, path digests and notification response identities remain compatible. Notifications use copy wording and preserve image-paste routing.
- Task 3 checks passed: 9 Activity component tests, 5 SwiftPM Activity projection tests and 11 image-paste component regressions. Final Debug build succeeded; repository file-length lint reported 67 warnings and zero errors; `git diff --check` passed. Logs: `.build/copy-activity-component.log`, `.build/copy-activity-swiftpm.log`, `.build/copy-image-paste-component.log`, `.build/copy-activity-debug-build.log`, `.build/copy-activity-file-length.log`.
- Task 3 quality and final integrated review passed. Final review found a hardcoded developer screenshot output in the hosted test; removed that write while retaining the XCTest attachment. The focused viewport test passed again, as did repository file-length lint and diff checks. Logs: `.build/copy-picker-portability-view.log`, `.build/copy-picker-portability-file-length.log`. No production review findings remain. Changes remain uncommitted on `feat/ssh-image-paste`.
- Native IbudoDebug acceptance on unlocked Mac passed through the actual picker: local-to-mini, mini-to-local, and mini-to-mini between separate folders; binary, empty and Unicode/space-named files matched SHA-256. Copy more reset selections with both trees visible, and destination contents refreshed. Keep both, Skip and Replace worked. A disposable permission-denied destination produced the expected diagnostic; Retry failed succeeded after permission restoration. Activity rendered local/remote path labels and failure details. Notification delivery was observed in traces; notification clicking and foreground suppression were not manually exercised.
- Native cancellation exposed a normal wire race: after cancelling an in-flight remote read, its already-sent terminal reply was rejected as post-cancellation and degraded the shared helper with `malformed_frame`. The transport now discards one matching v1/sequence-1 response or error for a cancelled filesystem request, preserving exact channel matching, strict duplicate/invalid-frame handling and the validator's 4,096-ID retention bound. Dedicated regression failed before the fix and passed afterward; spec and quality reviews passed.
- Rebuilt Debug app passed native cancellation retest at 14:31 UTC: cancelled a 64 MiB relay, selected Copy more, and successfully copied another binary through the same pane-49 connection. Destination refreshed, source/destination hashes matched, and no partial or cancelled large file remained. Retest traces contained zero `malformed_frame`/remote-service-degradation events. Evidence: `.build/copy-ui-final-tail.ndjson`, `.build/copy-cancel-debug-build.log`. Updated live acceptance also verifies a new capture/copy after cancellation and passed in 8.604 seconds (`.build/copy-mini-post-cancel.log`). Both relay endpoints used mini, not two physical hosts.
- Removed only the UUID-named native acceptance fixture directories from this Mac and mini. Final repository file-length lint passed with 67 warnings and zero errors (`.build/copy-cancel-final-file-length.log`); diff checks passed.
- Root independently reran all 40 cancellation/transport/CWD transport tests successfully (`.build/copy-cancel-regression.log`, `.build/copy-cancel-cwd-regression.log`).
