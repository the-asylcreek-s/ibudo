# Managed SSH server implementation guidance

Read-only Sol source review, 2026-11-12. Implements IBD-11 after Git. See the parent [plan](2026-11-12-server-panel-services.md). No implementation or runtime verification claimed here.

## Required ownership

Move the complete connection into Go: private SSH master, terminal PTY, helper transports, CWD and transfers. GUI currently owns these through TerminalRuntimeRegistry, SSHOwnedConnection and SSHRemoteHelperBootstrapCoordinator; SSHOwnedConnection deinit closes the master. Moving only the SSH terminal child cannot satisfy GUI-closed operation.

Keep the existing session helper on targets, including install/digest/permission checks. Do not require a persistent Ibudo server on mini. Connection uses owner profiles, environment, keys and agent. Native selection/editor/presentation remain Swift.

## Prerequisites

1. Add explicit managed-resource attachment with connection ID and process generation. Existing generic server.get creates a local shell for an unknown terminal ID; it MUST NOT handle missing managed SSH sessions. Managed attach omits viewer commands/environment and cannot invoke local shell recovery.
2. Coordinate SQLite bootstrap using a stable sibling advisory lock. Swift takes exclusive across open/migrate/recovery; Go takes shared per complete database operation, opens without CREATE, validates supported schema, closes before releasing. Do not cache stale Go handles across recovery. Current schema version12 includes SSH migrations7-11.
3. Persist an installation-bound readiness record after successful GUI bootstrap so the server can reopen the existing store after restart with GUI absent. Missing/corrupt/unsupported storage fails explicitly and never runs app-wide migration or recovery from Go. No copied stores.

## Service and lifetime

Bounded profile read/list/mutation/import methods preserve IDs, revisions, ordered child rows, provenance, invalid records, recovery tokens and ordinary credential links. Import reads owner's OpenSSH Includes under existing limits, not ssh -G replacement semantics. Protect credential-linked deletion.

ssh.connect accepts profile reference, expected revision and operation ID. Go builds argv matching SSHArgvBuilder from stored profile. Connection record owns installation/epoch, connection/terminal IDs, generation, profile revision, immutable launch config, mux socket and helper state.

Transitions: accepted, starting, authenticating, connected, disconnecting, disconnected; failed process and lost epoch distinct. Helper readiness separate from terminal connectivity. Accepted connect/disconnect receipts outlive request connections, no blind retries. Detach/GUI quit removes viewers only. Explicit disconnect owns termination and helper/transfer cancellation.

Expose typed helper forwarding carrying connection ID/generation. Reuse internal Go protocol framing/validators through exported sshclient package. Keep primary/filesystem/lazy Git/upload transports and CWD state in Go.

## Protected credentials

Keep Swift Keychain adapter's WhenUnlockedThisDeviceOnly and userPresence policy. Generic remote host API has no protected secret retrieve/save/delete operations. Remote edits cannot change credential links or indirectly delete protected credentials. UI and API show local_authentication_required for prohibited operations.

Local protected insertion retains existing PTY privacy and generation checks. Eligibility must come from direct local GUI peer identity, not claimed isLocal/installationID. Unix same-UID alone is insufficient once a forwarding process exists. No biometric proxy or exported secrets. Ordinary interactive input and owner keys/agent remain available. Do not infer authorization from SSH prompt strings.

## Evidence needed

Cross-language profile fixtures and schema validation; bootstrap/recovery race and missing storage tests; exact managed attach rejects missing/stale resources without creating shell; two/zero viewers, lost connect response and explicit disconnect races; helper CWD/Files/Git/transfers after GUI detach; forged-local credential rejection and preserved local insertion.

Actual IbudoDebug mini workflow must include GUI quit/reopen and attach to the SAME server-owned SSH connection, with direct owner process evidence. Preserve production Ibudo and unrelated remote jobs.

## OpenSSH import compatibility map

Source inspection during implementation, 2026-11-12. Existing parser is `IbudoServices/SSH/OpenSSHConfigImporter.swift`; contracts are `IbudoCore/SSH/SSHImportContracts.swift` and provenance in `SSHProfileContracts.swift:318`. Native flow is `Ibudo/SSHImportCoordinator.swift`, with confirmation through `RuntimeLaunchBootstrap.makeSSHImportConfirmation` and `SSHProfileStore.insertImportedCandidates`.

- Preserve limits: include depth16, occurrences256, distinct physical files256, bytes per file8MiB, evaluated bytes32MiB counting repeated cached occurrences, reason codes16, outcomes256. Glob traversal has a total256-visit budget and must discard partial matches when exceeded.
- Missing or disappearing root yields empty preview. Nonregular/binary/invalid UTF8 root yields invalid-root; unreadable root yields unreadable-root. Included-file failure rejects its dependent block, preserving independent outcomes.
- Includes resolve relative to the containing file; `~/` uses owner home. Explicit external includes are allowed. Only `*` and `?` glob patterns are expanded, in lexical path order. Physical resource identity detects hardlink/symlink cycles and shares cached bytes, while each occurrence retains its path/provenance.
- Top-level Includes discover hosts. Includes within a Host merge directives; nested Host/Match rejects that dependent block. Global directives and unsupported Host selectors make later dependent literal hosts unsafe to import. Match-local directives do not contaminate later independent hosts. Do not replace this conservative parser with `ssh -G`.
- Duplicate scalar options reject; IdentityFile and SetEnv are additive. Preserve literal command quoting/escaping. LocalCommand requires PermitLocalCommand=yes; executable LocalCommand/ProxyCommand candidates are warned and unselected by default. Confirmation requires explicit executable-risk acknowledgement.
- Preview IDs use the existing deterministic16-byte wrapping hash over sourceID, selector, declaration start line and occurrence ordinal, separated by NUL. Preview timestamps are epoch. Committing selected candidates assigns new UUIDs and one transaction timestamp, preserves provenance/options, rejects credential links and rolls back on cancellation/failure.
- Declaration spans cover the whole Host block. Contributing spans exclude Include directives and retain source occurrence order. Preserve bounded sourceID/selector grapheme and byte limits, importer version and line limits.
- Existing tests in `OpenSSHConfigImporterSwiftPMTests.swift` cover parser grammar, Include order, exact budgets, binary/unreadable inputs, hardlink/symlink identity, expansion restrictions, cancellation and partial failure. Swift-exported JSON previews provide a useful cross-language golden comparison. Native diagnostics contain bounded counts/duration/error codes, never raw config or profile content.
