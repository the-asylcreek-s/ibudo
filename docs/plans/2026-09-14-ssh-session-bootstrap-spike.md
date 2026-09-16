# SSH session bootstrap spike

> Execute the implementation as one coherent slice, then perform spec and quality reviews before live acceptance.

**Goal:** Open saved-profile SSH panes with automatic Bash/Zsh cwd reporting, without server AcceptEnv or manual shell startup edits.

**Architecture:** Keep the existing remote helper, authenticated reports, and runtime generation binding. A managed interactive launcher carries only a nonsecret session locator and obtains the private channel through the exact owner-only helper socket. It loads the installed integration when starting the user's shell.

**Scope:** Active by default in this repository on the local spike branch. No feature/debug switch, additional worktree, commits, pushes, setup-guide/UI changes, or changes to remote sshd/user startup configuration. Manual SSH launches remain unchanged for this spike because their effective RemoteCommand is not known at the synchronous launch seam.

## Task 1: Implement automatic saved-profile activation

Ownership:

- Modify `IbudoCore/SSH/SSHRemoteCWDContracts.swift` to expose the nonauthorizing locator independently of the secret.
- Modify `IbudoTerminalRuntime/TerminalRuntimeContracts.swift` and add a focused SSH launcher builder if needed. Profile launches use the launcher and omit the channel from child environment and SendEnv; manual launches preserve their current behavior.
- Modify `IbudoTerminalRuntime/SSH/SSHRemoteShellIntegrationBootstrap.swift` to install the managed launcher/startup support from the verified helper, keeping installation recoverable and existing integration working.
- Modify `RemoteHelpers/ibudo-remote/internal/remotecwd/`, helper command dispatch, and ingress routing as required for bounded owner-only bootstrap claim and shell activation. Keep these changes cohesive and small.
- Add meaningful Go and SwiftPM tests in their existing modules. Add a focused controlled OpenSSH acceptance case if the existing fixture can exercise the managed profile path without broad rewrites.
- Regenerate helper artifacts and the Xcode project when needed.

Contract:

1. Saved-profile sessions work without an accepted Ibudo variable or a user-provided source line.
2. Bootstrap uses only the exact locator for the current interactive generation. No newest-file/session guessing.
3. The channel secret never enters argv, terminal output, tracing, stored shell scripts, or ordinary child environments. Disable shell tracing/allexport while handling private state. The nonsecret locator may appear in the managed launch command; document this deliberate relaxation of the previous locator privacy contract.
4. Initial channel acquisition relies on the existing remote-user ownership boundary, rather than prior secret possession. Validate locator, socket/publication ownership and modes, bound message size/time, and reject stale/unconfigured locators. Do not add network listeners or broader app actions.
5. Keep existing authenticated reports, sequence checks, generation invalidation, helper replacement behavior, and tool-route activation.
6. Preserve existing Bash/Zsh startup configuration and prompt composition without duplicate sourcing. Explicitly test and document any login/logout semantic differences introduced by managed startup.
7. Handle the race where the interactive process starts before helper installation/configuration. Use a bounded wait and fall back to an ordinary usable shell when support is missing or fails.
8. Unsupported shells fall back. Existing manual/configured RemoteCommand launches remain unchanged.
9. Keep shell startup files and server configuration untouched. Any temporary managed files are owner-only and have a defined lifecycle.

Required evidence:

- Test-first proof of the claim/activation behavior before implementation.
- `go test -count=1 ./internal/remotecwd` and relevant helper dispatch/server tests.
- Focused SwiftPM tests for profile/manual launch construction, no secret argv/env, and fallback command behavior.
- Real Bash and Zsh tests for cwd changes, startup composition, and missing integration fallback.
- `swiftlint lint --no-cache --only-rule file_length` exits successfully with no errors.
- Existing `just generate`, `just remote-helper-sync`, and `just build-debug-app` recipes as needed. All Xcode tests use shared DerivedData, serial execution, and `-enableCodeCoverage NO`.

## Task 2: Review and live acceptance

Coordinator owns verification artifacts and a concise spike result document. Fresh agents perform spec review, then quality review. The implementer resolves findings before acceptance.

- Controlled loopback SSH server has no AcceptEnv and no manual source lines. Verify actual cwd reporting and two same-account sessions staying isolated.
- Build and launch the changed IbudoDebug app. User authorizes testing on `adapt-dev` or `mega-dev`.
- Inspect remote setup read-only first. Prefer a host without the old setup; if old setup exists, ensure the new launch sends no channel and use the controlled fixture as the explicit no-setup proof.
- Observe cwd changes in actual Ibudo pane context/remote Files and corroborate through the local-control endpoint where available.
- Test a new session/reconnect and usable failure fallback. Preserve unrelated app tabs and dev-host files.
- Recheck remote startup-file hashes after testing. Remove only temporary files created by this spike.
- Record confirmed behavior, limitations, retained uncommitted changes, and whether this design merits production implementation.

Replan if private handoff requires storing secrets or replacing existing reporting, if startup behavior cannot be preserved within the spike, or if live testing would require changing server/user startup configuration.
