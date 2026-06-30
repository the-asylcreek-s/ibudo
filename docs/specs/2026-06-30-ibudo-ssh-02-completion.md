# Ibudo SSH 02 Completion Evidence

Date: 2026-06-30

Task: `ssh.02` SSH Terminal Pane

## Completed Scope

- Added first-class `.sshTerminal` pane contracts with separate SSH context, typed host intent, connection state, remote-capability placeholders, and lowercase `ssh <host>` fallback titles.
- Added structured SSH argv construction for system `ssh` without shell-string launch.
- Added host-managed PTY plumbing for SSH terminal sessions through Ghostty's in-memory terminal backend.
- Added SSH terminal runtime launch requests, registry preparation, adapter handling, close behavior, process-exit routing, and restore preparation paths.
- Added separate command actions:
  - `ssh.open_new_pane_modal` opens the manual-entry picker and is payload-free for command palette and keymap use.
  - `ssh.new_pane` requires a `host` payload and creates the SSH pane directly.
- Added the storage-free SSH picker state and view for host, optional user, and optional port.
- Wired SSH pane creation through workspace-tab pane operations, Bonsplit mappings, runtime bootstrap, action dispatch, session persistence, and command palette root search.
- Persisted SSH pane context separately from local terminal context and restored SSH panes as fresh reconnect candidates.
- Kept SSH panes terminal-like for focus and close policy while preventing SSH panes from projecting or mutating local cwd.
- Routed SSH title metadata separately from local terminal cwd metadata.

## Verification Commands

```sh
swift test --filter SSHActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testSSHOpenNewPaneModalOpensPickerWithoutCreatingPane
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testSSHNewPaneWithoutHostFailsWithoutCreatingPane
just focused-test IbudoUnitTests IbudoUnitTests/AppShellSSHPickerTests
just build-debug-app
git diff --check
```

Results:

- `swift test --filter SSHActionSwiftPMTests`: exited 0.
- `swift test --filter IbudoCommandsSwiftPMTests`: exited 0; Swift Testing reported 201 tests passed.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testSSHOpenNewPaneModalOpensPickerWithoutCreatingPane`: exited 0.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests/testSSHNewPaneWithoutHostFailsWithoutCreatingPane`: exited 0.
- `just focused-test IbudoUnitTests IbudoUnitTests/AppShellSSHPickerTests`: exited 0.
- `just build-debug-app`: exited 0.
- `git diff --check`: exited 0 with no output.

## Evidence Map

- SSH core contracts and argv building: `IbudoCore/SSH/SSHTerminalPaneContracts.swift`, `IbudoCore/SSH/SSHArgvBuilder.swift`, `SwiftPMTests/IbudoCoreSwiftPMTests/SSHTerminalPaneContractSwiftPMTests.swift`, and `SwiftPMTests/IbudoCoreSwiftPMTests/SSHArgvBuilderSwiftPMTests.swift`.
- Workspace-tab pane model and focus behavior: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`, `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`, and `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+SSHTerminal.swift`.
- SSH actions and root-search behavior: `IbudoCommands/BuiltInActions.swift`, `IbudoCommands/SSH/SSHActionHandlers.swift`, `IbudoCommands/RootSearch/ActionRootSearchSource.swift`, and `SwiftPMTests/IbudoCommandsSwiftPMTests/SSHActionSwiftPMTests.swift`.
- Manual-entry UI: `IbudoAppShell/SSH/SSHPickerModels.swift`, `IbudoAppShell/SSH/SSHPickerView.swift`, `IbudoAppShell/AppChrome/AppShellView.swift`, `IbudoAppShell/Windowing/MainWindowView.swift`, and `IbudoTests/AppShellSSHPickerTests.swift`.
- Runtime launch and PTY integration: `IbudoTerminalRuntime/TerminalRuntimeContracts.swift`, `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift`, `IbudoTerminalRuntime/HostPTY/`, `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift`, `IbudoTerminalRuntime/Adapters/HeadlessTerminalRuntimeAdapter.swift`, and `SwiftPMTests/IbudoTerminalRuntimeSwiftPMTests/TerminalRuntimeRegistrySSHTests.swift`.
- App runtime wiring: `Ibudo/RuntimeLaunchBootstrap.swift`, `Ibudo/TerminalRuntimeBootstrap.swift`, `Ibudo/PaneActionRuntimeDispatch.swift`, `Ibudo/TerminalExitRouter.swift`, `Ibudo/TerminalMetadataCoordinator.swift`, and `Ibudo/WorkspaceTabActionRuntimeHandlers.swift`.
- Persistence and restore: `Ibudo/SessionPayloads.swift`, `Ibudo/SessionSnapshotProjection.swift`, `Ibudo/SessionRestorePlanner.swift`, `Ibudo/SessionRestorePlan.swift`, `Ibudo/AppSessionRestoreBootstrap.swift`, `Ibudo/SessionPersistenceCoordinator.swift`, and related session/restore tests.
- Input design and implementation plan: `docs/specs/2026-06-30-ibudo-ssh-02-design.md` and `docs/plans/2026-06-30-ibudo-ssh-02.md`.

## Review Evidence

- Spec-adherence review found the implementation aligned with the updated `ssh.02` scope after the action split, `host` payload rename, `workspaceTab` context, lowercase pane titles, and identity-file removal.
- Quality review approved the split-action implementation with no blocking issues.

## Deferred Scope

- User-owned UI verification is not claimed here.
- Trusted remote cwd tracking remains `ssh.03`.
- Helper bootstrap, helper install/update, SFTP, remote file reads, and remote filesystem RPC remain `ssh.04`.
- Remote file tree and preview remain `file-preview.06`.
- Remote Git, browser proxying, composer/snippet SSH paste retargeting, SSH profile management, credential storage, keychain flows, ControlMaster, tmux/mux ownership, scrollback restore, command replay, and automatic upgrade of local-terminal `ssh` commands remain out of scope.
