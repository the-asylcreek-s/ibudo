# Managed SSH upload picker implementation plan

> **For agentic workers:** Execute tasks sequentially, with specification and quality review after each. Do not commit or create a worktree.

**Goal:** Upload one or several local files to a chosen folder on an active managed SSH server through the approved Compact trees modal.

**Architecture:** A captured managed-session capability owns remote browsing and a bounded disk-to-SSH upload stream. A native sheet owns the local selection, remote destination, and batch state. Existing Activity, trace, notification, command, and theme infrastructure supplies the app integration.

**Tech stack:** Swift/AppKit/SwiftUI, existing OpenSSH owned connections and Go remote helper, GRDB Activity.

**Source spec:** Compact trees variant A in `docs/spikes/2026-10-09-upload-picker-prototype.html`, with the user's corrections: use Ibudo Gruvbox theme, folders are navigation-only, session labels contain no tab/pane context, leave existing PNG paste unchanged.

## Contract

- Work in the existing checkout on `feat/ssh-image-paste`. Preserve committed image paste behavior, including PNG capture, queue, clipboard restoration, and deadline. This change does not add arbitrary-file clipboard paste.
- Add a discoverable `Upload files…` command and appropriate existing menu/SSH action access. A native two-pane sheet isolates its keyboard input from the terminal and restores prior focus on closing.
- Left: compact local filesystem tree with folder expansion and parent/home navigation, regular-file single/Cmd/Shift selection, filename/size rows, selection preserved across folders, and inspectable count/total-size summary. Directories and special files cannot enter the upload batch. Do not delete or move sources.
- Right: active managed SSH sessions with simple profile/host labels, defaulting to the originating eligible session. Bind identity independently of focus; never retarget after disconnect/replacement. Remote directory tree, parent/home navigation, and full selected destination remain explicit. A unavailable helper/session or unreadable directory is shown with retry, not silently substituted. Reuse existing read contracts under a dedicated captured-session authorization.
- Use Ibudo theme tokens and existing compact chrome. Do not hardcode prototype colors, make a second file manager, or add folder uploads/downloads/sync.
- Upload starts only after files and a usable destination exist. Freeze that batch/session/destination while running. Each file streams from disk in bounded chunks, with source identity/size validation, bytes/count progress, cancellation, and idle/stall handling rather than a short fixed total deadline. Throttle UI/trace updates.
- Preserve filenames. Use Keep both by default for collisions; support an explicit per-batch collision choice of Keep both, Replace, or Skip in the destination area. Replace must be user-selected, never implicit. Same-named source files must receive distinct results under Keep both. Directories must never be overwritten as files.
- Write a private partial in the destination filesystem, validate byte count and explicit client commit, then publish atomically. Source change/read failure/cancellation before commit must not publish. Use race-safe no-clobber publication for Keep both/Skip, and atomic replace for explicit Replace. Clean only operation-owned partials. Validate acknowledgements and bind them to the chosen operation/path. Ambiguous post-commit disconnect must be reported as unconfirmed and must not be silently retried.
- Batch runs sequentially, continues past ordinary per-file failure, retains completed results, and retries only definitively failed files. Success, skipped, failed, cancelled/unconfirmed outcomes remain visible. User cancellation stops active/pending work; session close invalidates the captured connection. Completed remote files survive closure. Close during transfer must cancel safely, never orphan an unobserved transfer.
- Footer: preparing/browsing loader as needed, measured upload progress, Upload/Cancel, then summary, retry failed, and Done. Do not automatically paste paths for picker uploads. Offer copy of successful paths in results.
- Record one Activity event per file attempt and a correlated batch trace, including session/batch/file IDs, byte totals, phase, duration, cancellation, failures, publication outcome, and notification outcomes. No file contents, credentials, or raw sensitive command arguments in telemetry. Reuse existing Activity history and navigation.
- Native failure notifications and background-success notifications must coexist with image-paste notifications, using the installed notification delegate. Permission cannot block uploads. Click reveals relevant picker result or Activity in an available window without selecting another server as the origin.

## Ownership and tasks

### Task 1: Captured-session browsing and streamed transfer

Own new upload contracts in IbudoCore/IbudoTerminalRuntime, narrow changes to SSH owned connection/process/bootstrap/store/registry, the Go helper upload command and tests, and focused SwiftPM runtime tests. Existing files are discovery-guided; prefer cohesive upload/input-stream files over growing capped files.

Execute as two sequential reviewed slices: 1a owns the Go streaming upload command, bounded protocol, atomic publication, browse-home response, tests and helper bundle synchronization; 1b owns Swift captured-session inventory/browse/streaming transport and its tests using the settled helper contract.

- Inventory/capture eligible managed sessions and bind process, capability session/connection, and launch identity. Reuse existing list/stat protocols while allowing the modal's selected session and destination independently of focused pane.
- Add a separate streamed upload path using the installed remote helper and authenticated owned SSH connection. Preserve existing process Data callers and image path. The existing bootstrap transport script identifies the installed version/platform helper path; prefer carrying an upload channel factory through the same contract rather than reconstructing SSH configuration.
- Implement safe destination publication in a dedicated Go helper upload package/subcommand. Use a byte stream and a final commit signal after source validation; do not carry large files as JSON/base64 frames.
- Tests must exercise exact bytes, bounded reads/backpressure, source change/missing/type failures, stalls/cancel and master preservation, same-name policies and races, partial cleanup, arbitrary safe names, malformed acknowledgements, stale-session denial, and focus-independent browsing. Use meaningful cases rather than mirroring implementation.
- Evidence: focused Go tests, focused upload SwiftPM tests plus existing image/streaming regression tests; repo-wide file_length lint. Do not change protocol contracts unrelated to uploads.

### Task 2: Native picker, command, and batch execution

Own new app/app-shell Upload files, native sheet coordinator, local tree enumeration, selection/batch controller, existing command/menu composition seams, and corresponding pure/component tests. Only tiny hooks in IbudoApp.swift, which starts at 976 lines.

- Implement the approved layout and selection/navigation rules against Task 1 APIs. Reuse existing file-tree row/theme conventions without changing the single-selection sidebar behavior.
- Integrate command routing and native modal isolation. Handle no active sessions, unavailable helper, stale async results after switching server, disconnected selected session, permission errors, and close/focus lifecycle.
- Wire real sequential upload progress/results, collisions policy, safe retry, cancel, and Copy paths. Keep local filesystem work off the main actor and lazy-load expanded folders.
- Evidence: selection/batch/state tests in SwiftPM where pure; AppKit sheet/routing lifecycle in correct component or hosted target. Generate project, build IbudoDebug, file_length lint.

### Task 3: Activity and native notifications

Own a narrow upload observation/composition owner and existing Activity/notification integration seams. Do not duplicate the Activity panel or install a competing UNUserNotificationCenter delegate.

- Record bounded progress/phase telemetry and persisted per-file outcomes, with batch correlation and copyable retained successful remote paths where appropriate.
- Add separate upload notification payload/handler alongside image notifications, preserving early-response buffering and permission behavior. Navigate to the original available window/picker results or exact Activity details after closure.
- Evidence: Activity lifecycle/retry IDs, permission denied, failure and background-success visibility, unique requests, click routing/closed origin, existing image-notification regression tests. Debug build and lint.

### Task 4: End-to-end acceptance

Own any focused acceptance fixtures/tests and feature-only fixes identified by review. Orchestrator owns live IbudoDebug UI inspection.

- Exercise the native command and compact Gruvbox modal, multi-selection across folders, server selection, navigation, upload progress, cancel, retry, and keyboard isolation.
- Use only IbudoDebug and disposable files/destination on `mini`. Verify remote bytes/hashes, names, collision policies, source preservation, and destination persistence. Verify Activity/traces. Remove task-owned disposable artifacts afterwards.
- Verify large-file behavior with a bounded-memory source and a transfer lasting longer than 30 seconds where feasible; distinguish live evidence from automated timeout tests. Check existing PNG paste remains unchanged and its targeted regressions pass.
- Final independent review covers the full diff. Run `git diff --check` and repo-wide file_length lint successfully. Record evidence and genuine limitations.

## Repository and verification rules

- No commits, pushes, PRs, production app installation, or worktrees. The prior commit request covered the completed image-paste feature only.
- SwiftPM pure tests go under the existing target test folders. Xcode uses shared DerivedData from justfile, serial workers, `-enableCodeCoverage NO`, and `just focused-test`/build-for-testing workflows. Do not run simultaneous builds against shared state.
- After source additions, update project.yml where membership requires it and run `just generate`. Do not suppress file_length or edit unrelated tests.
- No reusable build artifacts under /private/tmp. Use project .build for logs and fixtures. Do not modify task catalogs or unrelated documentation.
- Replan if the existing helper cannot supply the required captured-session upload safely, if tree navigation would need broader server access than the user selected, or if a shared-file change threatens paste behavior. Resolve routine implementation choices within this contract.

## Execution evidence

- Task 1a complete, specification and quality reviews passed. Focused Go race tests, full Go tests, helper bundle sync/verification passed. The reviewer reproduced and the implementer fixed a symlink/`..` acknowledgement mismatch by rejecting noncanonical destinations before opening them. A real SIGTERM test caught blocked stdin cleanup on macOS; pollable input now permits graceful cleanup. The protocol is documented in `RemoteHelpers/ibudo-remote/internal/upload/PROTOCOL.md`.
- Existing baseline limitation: full `go vet ./...` reports unreachable code at `internal/remotetool/actions.go:106`; focused vet for the changed packages passes. Abrupt SIGKILL/crash can leave a private partial; post-commit acknowledgement loss is unconfirmed. These are represented explicitly in the protocol.
- Task 1b complete, specification and quality reviews passed. Swift streams bounded chunks over the captured owned connection, verifies source identity, and distinguishes unconfirmed publication from known failure. Review regressions cover malformed acknowledgements, exact UTF-8 filename/path identity, and Go-compatible extension splitting for combining characters. Focused upload tests passed (14 XCTest and two Swift Testing tests; the existing opt-in mini test skipped), along with existing streaming/paste checks, project generation, and repository file-length lint.
- Task 2 complete, specification and quality reviews passed. Eleven component tests, Debug build, file-length lint, and diff checks passed. Review fixes cover out-of-order folder loads, source metadata retries, and revealing completed results during an active batch. Live input diagnostics confirmed that synthetic click events carry Cmd/Shift flags while global modifier state can be zero; selection now reads the activating event. Temporary diagnostics were removed and live Cmd/Shift selection passed.
- Preliminary native acceptance passed: View menu and command-palette launch, local/remote path navigation, cross-folder selection, Unicode/spaced filenames, and Keep both. The first single-file upload and a three-file batch to mini matched local SHA-256 hashes; originals remained unchanged. Testing used a disposable Debug profile routed to mini's configured LAN address while retaining strict verification against its existing host key, because the `mini` DNS alias was unavailable. Activity/notification acceptance is recorded below.
- Task 3 complete, specification and quality reviews passed. The final combined component run passed all 30 tests, including existing image-paste notification regressions. Known helper failures have readable UI messages and allowlisted diagnostic codes; arbitrary exception text is excluded from telemetry. Confirmed paths use a digest so redaction/truncation cannot expose an altered copy target. Debug build and repository file-length lint passed.
- Final independent cross-layer production review passed. Its stale test-expectation finding was corrected and the full 30-test component set rerun successfully. Final focused SwiftPM verification passed 28 XCTest tests with one existing opt-in mini test skipped, plus two Swift Testing tests. The actual picker was exercised separately against mini.
- Final live acceptance: a throttled 64 MiB transfer completed in 67,740 ms and matched SHA-256 `87d287f29497824edb3e1a50922ca47088954e32750b5ae02f35bf25719c639d`. A separate cancellation left its destination empty, including private partials. A destination permission failure and successful retry produced distinct Activity attempts with the same batch/file IDs. Keep both, Skip, and explicit Replace preserved/replaced the intended contents as verified by hashes. Activity displayed the confirmed path and Copy remote path control. Local source hashes remained unchanged.
- Notification verification boundary: macOS authorization and acceptance of the live failure notification were confirmed in traces. Foreground success suppression was observed, and permission, background visibility, unique requests, buffered responses, and exact-result/Activity click routing passed component tests. The macOS Notification Center UI timed out through computer use, so visible banner delivery and clicking a system banner were not independently verified.
- Task 4 complete within that verification boundary. The final readable permission error was also confirmed in the native sheet. All four local source hashes were checked again before removing the owned local/remote fixtures. The disposable SSH pane/profile was removed and the original mini profile retained. Task 2 logs are retained in `.build/upload-picker-task2-logs/`; final component/runtime logs are `.build/upload-task3-final-combined.log` and `.build/upload-final-swiftpm.log`. Changes remain uncommitted on `feat/ssh-image-paste`.

### Picker refinement after screenshot feedback

- Replaced successful filename/path result rows with compact outcome counts. Failure details remain in a bounded scroll area; cancellations have a separate count.
- Removed Copy successful paths from the picker. Activity retains diagnostic paths.
- Combined REMOTE DESTINATION and the session dropdown into one header row. Both tree boxes share aligned bounds; the collision picker sits below the remote tree opposite the local selection summary.
- Included read-only regular-file rows in remote listings and refreshed the captured destination after batches containing successful uploads. Session/generation guards reject stale refresh responses.
- Verification: 13 focused UploadPickerModelTests passed; final Debug build passed; repository file_length passed with 67 warnings and zero errors. Spec and quality reviews passed. Live IbudoDebug screenshot confirmed aligned boxes, header, and footer placement.
- Live six-file upload was not completed: mini hostname resolution failed, and native UI automation could not reliably inspect the temporary SSH profile editor. Direct SSH using the existing pinned mini host key worked. The temporary duplicate profile, six local fixtures, and empty remote fixture directory were removed. Refresh behavior is verified by focused model tests, not a new live upload.

### Upload more and folder-panel entry point — October 10

Approved behavior: after a completed batch, Upload more clears selected files, results, and progress, re-enables navigation/session selection, and preserves the current session, both folder locations, and collision policy. Each reset starts a new batch identity and refreshes local file captures. Old Activity entries and notification destinations remain attached to the original batch. Retry failed is shown only for retryable failures.

A folder-header upload icon appears beside refresh only for a managed SSH profile. It uses the existing upload action with the represented pane/profile and remote root, independently of another pane's focus.

October 10 implementation and verification:
- Implemented Upload more with fresh batch/file IDs, cleared source captures, preserved browsing/session/policy state, and conditional Retry failed. Old-batch notification reveal is rejected and falls back to persisted Activity.
- Added square.and.arrow.up beside refresh for managed SSH folder contexts. Dispatch carries represented pane/profile/root and validates the target again before presentation. Action traces distinguish target pane/profile from ambient focus.
- Spec and quality review passed. 60 focused component tests passed, Debug build passed, and repository file_length passed with 67 warnings and zero errors. Final logs: .build/upload-more-tests-verified.log, .build/upload-more-debug-build.log, .build/upload-more-file-length.log.
- Initial source-cache test fixture exposed macOS /var versus /private/var path differences. The final test selects the actual listed entry path, matching production selection, and confirms changed-file recapture across two batches. No production path workaround was added.
- Live IbudoDebug accessibility inspection confirmed upload beside refresh on managed mini and absent on the local file panel; dispatch traces contained the exact target pane/profile. Native capture returned blank images and ScreenCaptureKit errors when opening the sheet, preventing completion of the planned live two-batch upload. Automated tests cover the reset and target behavior; no live two-batch success is claimed.
- Removed the temporary mini pane and all six local fixtures plus both empty remote destination folders. No test profiles, commits, or worktrees were created.

### Upload-more blank tree and picker filters — October 10

User recording shows a local tree scrolled near its end, a completed skipped upload, then a blank local viewport after Upload more until an upward scroll. Hosted production UploadPickerView reproduction with 160 entries confirmed the same blank raster after reset. The model temporarily clears localChildren while preserving the same scroll/lazy subtree; after async reload the view retains an incorrect shortened document extent despite restored rows. This is a normal code state transition, not stale configuration.

Approved work: retain visible rows while refreshing source captures and folder snapshots, then publish the refreshed snapshot together; add independent local and remote Dot/Noise filter rows immediately beneath navigation, using FileTreePolicy and the existing folder-panel control style. Preserve filters across Upload more, explicit selections across filtering, and make Shift range selection follow only visible rows.

Implementation and verification:
- Kept local rows visible during reset and published refreshed listings together. Replaced the two outer lazy stacks with regular stacks: each wrapped one already-eager recursive subtree, and filtering while scrolled reproduced the same stale document extent independently of reset.
- Added shared-style Dot/Noise controls beneath both navigation rows, independent filter states, recursive filtering, visible-row Shift selection, and filtered empty states. Upload more preserves filters and filtering preserves explicit selections.
- The hosted production-view regression first reproduced the blank raster, then verified visible rows after reset and after filtering near the bottom in both panes. Tree alignment also passes. Inspected exported post-fix viewport images directly.
- All 25 focused picker tests passed; Debug build passed; repository file_length passed with 67 warnings and zero errors. Spec and quality reviews passed. Logs: `.build/upload-reset-final-test.log`, `.build/upload-reset-debug-build.log`, `.build/upload-reset-file-length.log`.
- Verification uses an AppKit-hosted production picker with rendered viewport assertions. No new live SSH upload or manual end-to-end interaction is claimed for this refinement. Changes remain uncommitted.
