# SSH Startup Progress Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Show truthful, per-pane startup progress for saved-profile SSH sessions and a useful recovery state when directory tracking does not activate.

**Architecture:** Project existing capability lifecycle and authenticated cwd into transient pane startup state. Render a compact SwiftUI strip below the persistent terminal host. Readiness requires authenticated cwd; terminal output and titles never establish readiness.

**Tech Stack:** Swift, SwiftUI, existing SSH runtime and SwiftPM tests.

**Source Spec:** Approved conversation design: connecting, remote checks, installation when needed, remote services, directory tracking, ready; elapsed time, completed steps, details and reconnect.

## Task 1: Complete startup progress flow

**Ownership:** Modify IbudoCore SSH progress/snapshot contracts, IbudoTerminalRuntime SSH event projection, IbudoPaneRuntime context projection, IbudoAppShell SSH progress presentation, and Ibudo terminal rendering/composition. Add focused pure tests under the corresponding SwiftPM test targets. Root owns this plan, checkpoint commit, and final live validation.

**Contract:**

- Scope the managed progress UI to saved profiles. Leave manual SSH and local terminal presentation unchanged.
- Use actual events for connecting/checking/installing/starting services. Installation is conditional on actual upload/update work, never inferred from fabricated sequential completion. Keep the phase history bounded and non-persistent.
- Use a spinner, elapsed time and concise readable copy. Details expose step state and safe failure information; never credentials, environment, raw command arguments or secret identifiers.
- Helper ready means enabling directory tracking. Only accepted authenticated cwd makes the flow ready. Retain a compact ready state rather than an indefinite spinner.
- No new PTY marker parser or remote protocol is required. If authenticated cwd has not arrived within 30 seconds after helper readiness, show the conservative state "Directory tracking hasn’t started" with guidance that terminal prompts may still need attention. This is an observation timeout, not proof the remote shell fell back. A later valid report recovers to ready.
- Failed/degraded/ended capability or failed/exited process must stop misleading progress, preserving accurate reasons. Reset state/timestamps for each connection generation; late events from old connections must not change the current pane. A terminal title or requested cwd cannot mark ready.
- Keep the terminal NSView mounted and input accessible during all progress changes. Do not cover authentication prompts or replace the terminal with loading content.
- Reconnect uses the existing saved-profile connect action to open a fresh connection, leaving the existing terminal intact; label/help must make this clear. Details and reconnect must target their owning pane/profile, including when another pane is focused.
- Keep known startup latency and Bash login semantics unchanged. Do not expand into manual SSH bootstrap or a general notification/progress framework.

**Verified seams:** TerminalRuntimeBootstrap.paneContentRenderer receives PaneContentRenderRequest with sshTerminalContext. TerminalRuntimeHostRendering builds TerminalHostView. RuntimePersistenceComposition+Bindings owns single capability/CWD projection callbacks; views must not replace them. WorkspaceTabStore.updateSSHTerminalRemoteCapability accepts generation-scoped snapshots. The coordinator receives actual helper diagnostic events with process roles. Discover the narrow existing profile-connect dispatch injection before wiring Reconnect.

**Evidence:** Pure tests for warm/cold stages, helper-ready versus first cwd, requested/title-only cwd, missing-report timeout, late recovery, failure/exit, reconnect/reset and stale generation rejection. Run focused SwiftPM suites, generate project membership as required, build IbudoDebug using just build-debug-app, and run repository file_length lint with no errors. Root verifies two live adapt-dev sessions through Computer Use: changing steps, elapsed time, details, readable ready state, interactive shell, independent cwd, and fresh reconnect. Verify fallback rendering with a deterministic test seam where a real failure is impractical. Preserve remote rc/sshd config, user's original panes, and normal checkout. No additional commits or pushes are authorized for this task.

## Verification results

- Bootstrap checkpoint committed as `1874591` (`feat(ssh): bootstrap remote cwd for saved profiles`). The startup-progress follow-up is the retained application implementation, with the status strip below the terminal.
- 35 focused SwiftPM tests passed across five suites; 36 TerminalRuntimeBootstrapTests component tests passed. The component regression first reproduced stale Bonsplit render content and then passed after progress was synchronized into the existing surface.
- `just build-debug-app`, project generation, repository file_length lint (zero errors), and `git diff --check` passed.
- Independent specification and quality reviews passed, including re-review of visible-pane synchronization.
- Rebuilt IbudoDebug on adapt-dev visibly advanced through environment checks and remote-service startup with a spinner and elapsed time, then reached Ready on authenticated cwd. Warm-launch Details omitted installation and retained completed steps. Details stayed open across transitions, and terminal input remained available.
- Interrupting only the disposable pane's local primary helper transport produced Remote services interrupted while its interactive terminal remained usable. Reconnect opened a fresh adapt-dev pane, which reached Ready and reported /usr; the original pane retained its interrupted state and /etc. Switching panes preserved their separate states.
- The missing-report timeout and late recovery were verified with deterministic runtime tests. Real password/host-key challenges were not exercised; the live host used existing SSH authentication.
- All test panes were closed, the original pane selection and unfiltered SSH list restored, and the final dev build left running. Remote .bashrc/.profile hashes were unchanged and no managed .session-* directories remained.
- A saved mega-dev session restored after quitting and relaunching IbudoDebug, reached Ready in 12 seconds, accepted commands, and reported authenticated cwd after changing to /etc. Fresh adapt-dev attempts stalled before authentication in both Ibudo and IbudoDebug while existing connections stayed usable; this did not establish a Debug-specific restoration defect.
- Pre-commit verification on September 15 passed 23 focused SwiftPM tests, the TerminalRuntimeBootstrapTests component suite, an application build, and repository file_length lint with zero errors. The first component build found an Ibudo module cached by an older compiler; rebuilding the application with the current toolchain resolved the failure without source changes.

## Remaining production work

The progress UI is integrated application code, not a disposable prototype. It does not resolve the bootstrap limitations recorded in `docs/spikes/2026-09-14-ssh-session-bootstrap.md`: Bash login-shell semantics, first-prompt delay, and manual-connection coverage. Live password and first-use host-key challenges also remain unverified. Keep the original spike report as the feasibility record rather than treating startup feedback as proof that all compatibility work is complete.
