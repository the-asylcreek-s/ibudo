# Ibudo ssh.09 Completion Evidence

Date: 2026-07-16

Task: `ssh.09` OpenSSH-Owned Trust And Evidence-Backed Lifecycle

Design: `docs/specs/2026-07-16-ibudo-ssh-09-design.md`

Plan: `docs/plans/2026-07-16-ibudo-ssh-09.md`

Status: **In progress — closeout blocked**

## Implemented Scope

- Added immutable manual and profile SSH pane launch identities. Profile launches
  use a resolved snapshot and isolated OpenSSH argv; manual launches retain native
  OpenSSH configuration ownership.
- Added direct SSH profile discovery and launch through Root Search with refreshable
  profile snapshots and selection-time profile re-resolution.
- Replaced connection-success projection with six locally provable process states:
  `notStarted`, `launching`, `running`, `launchFailed`, `cancelled`, and `exited`.
- Added generation-scoped exec, wait, cancellation, replacement, and close-preflight
  handling so stale callbacks and exit-versus-cancel races cannot overwrite the
  accepted lifecycle result.
- Added static launch-identity persistence and restore with fresh process generations
  and no restored live-process claim.
- Added privacy-bounded SSH lifecycle diagnostics and kept exit `255` unclassified.
- Added an isolated loopback OpenSSH acceptance fixture covering unknown, changed,
  revoked, and prompt-suppressed behavior without giving product code ownership of
  known-host parsing or writes.
- Added a UTF-8 locale fallback for profile PTYs after live verification on
  `lasyl-book` proved that an unset remote locale caused repeated zsh redraw output.
  Profile argv forwards only `LC_CTYPE` unless the profile explicitly owns a locale
  through `SetEnv`.

## Boundary Held

- System OpenSSH remains authoritative for host-key interaction, effective config,
  authentication, trust persistence, and protocol output.
- Ibudo does not parse terminal output into SSH lifecycle state and does not claim
  connected, authenticated, or remote-ready from local process liveness.
- No SSH profile editor or panel, credential insertion, Keychain integration,
  administrator-password flow, transport rewrite, or custom known-host store was
  added.
- Session persistence stores static launch identity only. It does not persist a PID,
  generation, live lifecycle state, or `lastSuccessfulConnectionAt` update.
- Manual SSH panes continue to use the existing picker and native OpenSSH config.

## Exit-Criteria Evidence Map

| Catalog criterion | Evidence | Closeout state |
| --- | --- | --- |
| Unknown, changed, and revoked interaction remains visible. | `SSHOpenSSHAcceptanceTests.swift`; isolated fixture and real terminal adapter coverage. | Implemented; final acceptance rerun pending |
| Effective known-host sources remain authoritative and uninterpreted. | Fixture-owned trust paths; OpenSSH-owned accepted write assertions; no product known-host parser or writer added. | Implemented; final source and acceptance review pending |
| Terminal output is not parsed for SSH state. | `SSHProcessLifecycleReducer`; `TerminalRuntimeRegistrySSHTests.terminalTextNeverChangesSSHProcessLifecycle`. | Automated evidence present |
| Six local lifecycle states are proven. | `SSHProcessLifecycleContractSwiftPMTests`; registry lifecycle, wait, generation, and real-child race tests. | Automated evidence present |
| Running never means connected. | Exec-evidence-only transition tests; action, Ports, persistence, and diagnostics projection coverage. | Automated evidence present |
| Launch failure, cancellation, and exit remain distinct. | Spawn/exec failure, confirmed-close, exit-before-cancel, cancel-before-exit, and exit-255 coverage. | Automated evidence present |
| Manual and profile config boundaries remain distinct. | `SSHPaneLaunchIdentitySwiftPMTests`; `TerminalRuntimeBootstrapTests+SSHProfileDispatch`; `SSH09RuntimeIntegrationTests`. | Automated evidence present; user profile-launch signoff recorded |

## Recorded Verification

### Automated checks

- The focused locale and launch-identity regression run passed 15 tests across
  `SSHPaneLaunchIdentitySwiftPMTests` and `SSHLaunchEnvironmentSwiftPMTests`.
- `just build-debug-app` completed with `** BUILD SUCCEEDED **` before the live
  locale verification.
- `just format` completed successfully after the final locale tests.
- `git diff --check` passed with no output.

The complete plan verification matrix has not been freshly rerun after formatting.
This record therefore does not claim a green final SwiftPM, Xcode component, or
opt-in environment matrix.

### User-owned live verification

- The user reported that the profile-backed SSH behavior otherwise worked and
  isolated the prompt-input defect to `lasyl-book`.
- Runtime comparison proved the profile PTY reached the remote shell without a
  locale while a manual SSH pane negotiated UTF-8. The same Unicode multiline zsh
  prompt emitted repeated redraw bytes only in the non-UTF-8 case.
- After the narrow `LC_CTYPE` forwarding fix, the user confirmed the profile pane
  looked good.

This signoff covers the observed profile-launch and prompt-input scenario. It does
not replace the plan's final controlled unknown/changed/revoked acceptance rerun.

## Closeout Blocker

The repository-wide command required by the plan currently fails:

```sh
swiftlint lint --no-cache --only-rule file_length
```

After all first-party Swift roots were added to `.swiftlint.yml`, SwiftLint checked
669 files and reported nine serious file-length violations. Four affected files are
modified by ssh.09:

- `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`
- `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`
- `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/GhosttyTerminalRuntimeSwiftPMTests.swift`

Five additional failures are pre-existing, unmodified SwiftPM tests. They remain
outside ssh.09 scope unless explicitly authorized for cohesive splitting.

Because the required file-length command does not exit successfully, this document
does not claim final completion and the tracker must not yet say `Complete`.

## Publication State

- No ssh.09 commit has been created.
- No ssh.09 changes have been pushed.
- The work remains on local `main` pending a clean final verification gate.

## Tracker Gate

`docs/specs/2026-06-02-ibudo-task-completion.md` marks `ssh.09` as `In progress`
and links the design, plan, and this evidence record. Change both status markers to
`Complete` only after the file-length blocker and final verification matrix pass.

## Current Assessment

**IMPLEMENTED, CLOSEOUT BLOCKED.** The product behavior, lifecycle contracts,
OpenSSH ownership boundary, profile launch path, persistence, diagnostics, isolated
acceptance fixture, and locale correction are present. Final completion remains
blocked by the mandatory file-length gate and the fresh post-format verification
matrix.
