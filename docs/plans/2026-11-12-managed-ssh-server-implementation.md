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

## Helper ownership implementation map

Read-only Sol source review after prerequisite commit9b9e8baf. No runtime behavior verified by this map.

Smallest extraction: add exported `RemoteHelpers/ibudo-remote/sshclient`, following the existing `filesystem` and `gitrepository` wrappers. The server already imports this module through a local replace. Share protocol types/constants, hello canonical transcript, frame encoding/decoding and CWD channel generation. `internal/protocol.TransportState` is helper-side and cannot be the owner's client validator. Add client correlation/sequence handling in the facade. Existing Go frame decoding rejects unknown fields but accepts duplicate/missing zero-valued fields; preserve Swift's stricter exact-field and duplicate-key rejection.

| Responsibility | Existing source | New owner |
| --- | --- | --- |
| SSH master/private mux | SSHOwnedConnection.swift | Go connection |
| PTY launch | SSHSessionLauncher.swift | Go launch |
| Artifact catalog/validation | SSHRemoteHelperBundleLocator.swift | sshclient |
| Probe/install/start scripts | SSHRemoteHelperBootstrapCoordinator.swift, SSHRemoteHelperProbe.swift | sshclient |
| Shell integration install | SSHRemoteShellIntegrationBootstrap.swift | Go preserves existing script |
| Primary/filesystem framed client | SSHRemoteCapabilityProtocolTransport.swift | sshclient |
| Helper readiness/CWD | SSHRemoteCapabilityStore.swift | Go connection state |
| Lazy Git | SSHRemoteGitRuntime.swift, SSHRemoteGitTransport.swift | Go connection |
| Upload/copy jobs | SSHUploadSession.swift, SSHFileCopySession.swift, SSHFileUploadTransfer.swift | Go jobs |
| Context/UI/local file authorization | TerminalRuntimeRegistry+RemoteFiles.swift and composition | Native adapters |

Connection details:
- One private mkdtemp directory/socket `s`, maximum socket length86 bytes. Master command uses `ssh -M -N -S socket -o ControlPersist=no` plus base arguments.
- Every slave reuses that socket with `-F /dev/null`, ControlPath, ControlMaster=no, ControlPersist=no, ProxyCommand=/usr/bin/false, ProxyJump=none and PermitLocalCommand=no. Strip base `-i`/`-F`; PTY additionally sets ClearAllForwardings=yes. Missing mux must not silently authenticate independently or rerun proxy/local commands.
- Existing shell-owner trap ends master when PTY session exits. Preserve explicit process ownership, but GUI/viewer detach must not invoke termination.

Protocol details:
- Primary capabilities control/remote_tool.ingress; filesystem filesystem.transport; lazy Git git.transport with optional github.http. Protocol1/helper0.3.0. Per transport independent random32-byte challenge and secret. Verify HMAC-SHA256 canonical transcript, identity/version/platform/artifact digest/capabilities, constant-time MAC; release/zero secret/raw handshake buffers.
- LF JSON/base64 frames max1MiB, undecoded input2MiB, per-channel64 frames/4MiB and32 outstanding requests, historical request IDs4096. Primary/filesystem request sequence0, terminal response1, cancellation1 with empty payload; cancellation tolerates one queued terminal response. Git has independent per-request sequences,8 pending ops,3s cancellation grace and preserved didStart/dispatched uncertainty.
- Required primary/filesystem loss clears helper/CWD/tool/lazy Git state without declaring terminal disconnected. Accepted jobs must not inherit the request context cancelled by `host_connection.go` on viewer disconnect; use connection-owned contexts and receipts like Git.
- Session launch carries only CWD locator, clears IBUDO_REMOTE_CWD_CHANNEL, waits up to30s for launcher3 then falls back to ordinary login shell. Existing Go CWD channel format is `v1.<rawURL-base64 32-byte secret>.<rawURL-base64 16-byte locator>`; no secret in argv/environment. Preserve events before configure ack, generation/epoch validation, authenticated reporter sequence0 then strictly increasing sequence, retired-reporter rejection and64-retired limit. Invalid current reports clear CWD.

Artifact/install details:
- Manifest1 max256KiB, artifact64MiB, canonical safe relative paths/unique platforms/lowercase SHA256/required capabilities. Local artifact must resolve within bundle, regular non-symlink, exact0755/size/digest.
- Bounded NUL probe fields include uname/arch/home/exact self-check and optional integration readiness. Reuse requires decoded equality and canonical self-check bytes plus trailing LF.
- Upload unique `ibudo-upload-<32 lowercase hex>` candidate0600, execute0700, verify exact self-check and success marker, chmod0755 then atomic rename. Preserve symlink checks and candidate-only cleanup.
- Preserve established shell integration owner/mode/digest/render/lock/rollback/concurrent-install safeguards. Integration install is best effort; helper install and handshake are required.

Transfers retain the existing upload protocol's8192-byte bounded header/reply, ready ack, exact byte count, SHA256 commit and collision policies. Lost acknowledgement after commit is unconfirmed, never replayed. Copy relays64KiB chunks with expected revision, validates source before/after, rejects same-file replacement and preserves cancellation/progress/local atomic publication.

GUI lifetime traps to remove from ownership: SSHOwnedConnection deinit closes master; TerminalRuntimeRegistry+ImagePaste removes binding/closes master and is called by CloseLifecycle; protocol/Git/streaming-process deinits cancel children; upload object identity and weak-registry validators become stale on GUI loss. Replace identities with owner connection/generation/session IDs. Keep native pickers, security-scoped file authorization, clipboard/paste delivery and Keychain assistance. Replace concrete coordinator casts with narrow transport protocols where required, without redesigning panel presentation.


## Direct local credential adapter review

Read-only Sol review, 2026-11-12. Runtime validation remains required. The product boundary rejects remote viewers and ordinary forwarding processes; it does not promise resistance to code injected into the signed Debug GUI. No Mach/XPC service lifecycle is needed for this scope.

Use a dedicated one-request Unix connection with no FD sharing/inheritance. After the complete bounded request is read, obtain LOCAL_PEERTOKEN and validate its complete audit token with SecCode against the expected containing GUI designated requirement and executable location. Do not cache accept-time eligibility, hardcode CDHashes, or trust JSON identity/UID alone. The GUI must verify its expected local server peer before retrieving/sending protected Keychain bytes. Keep protected bytes out of generic exchange receipts and logs. Keep generation, pending ordinary input and atomic PTY delivery checks; uncertain partial writes never replay.

Apple XNU [uipc_usrreq.c](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/uipc_usrreq.c#L900) obtains LOCAL_PEERTOKEN via the peer socket's last_pid; [uipc_socket.c](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/uipc_socket.c#L400) updates that owner during socket operations. With an exclusive one-shot socket this identifies ordinary forwarders, but it is not immutable per-message identity. Therefore descriptor exclusion is a required invariant. Current UnixServerServiceTransport creates sockets without FD_CLOEXEC, and SSHTerminalSessionFactory has the one production forkpty/execve site. Protect socket creation+close-on-exec setup against that fork window, or prove child descriptor exclusion. RepositoryEnvironmentProcess already uses POSIX_SPAWN_CLOEXEC_DEFAULT. Avoid an unrelated PTY rewrite.

Acceptance: real signed owning GUI succeeds; unsigned same-UID client, wrong signed bundle, forged local JSON and actual Unix forwarding fail. Concurrent native shell creation must not inherit the protected socket. GUI disappearance, server/process generation replacement, queued ordinary input and partial writes fail safely. Native Keychain retains WhenUnlockedThisDeviceOnly/userPresence. Unsupported platforms expose no usable protected adapter. Debug's get-task-allow means no hostile same-user injection-resistance claim.


## Native connection projection and restore map

Root source review, 2026-11-12. TerminalRuntimeBootstrap.prepareSSHTerminal currently builds GUI argv from the embedded launch snapshot and calls synchronous registry preparation. TerminalRuntimeRegistry.prepareSSHTerminal creates SSHOwnedConnection, process/CWD generations and helper ownership; GhosttyTerminalRuntimeAdapter prepares an in-memory session box then starts the native factory after surface readiness. Replace production ownership with asynchronous server connect/attach and existing LocalServerTerminalSession.managedResource; no local argv/factory fallback.

Same-connection restore needs an optional server resource reference through BOTH SSHTerminalPaneContext Codable and SessionPayloads.SessionSSHTerminalContextPayloadV1/sanitizer, which currently discard live resource IDs. SessionRestoreRowDecoder currently revalidates embedded profile argv. Restore must query/attach exact saved installation/epoch/connection/terminal/generation, never infer a new connect from profile snapshot. Keep layout writes native and backwards-compatible; do not add a shared workspace migration.

Existing UI projection contracts: SSHProcessLifecycleSnapshot has process generation/state/launch failure/exit disposition/runtime duration; SSHRemoteCapabilitySnapshot has capability generation/sessionID/state/diagnostic/summary. Summary requires control+filesystem capabilities; sessionID is bounded256ASCII. SSHRemoteCWDSnapshot includes both generations, capability sessionID, reporterID, monotonic sequence and reported RemoteLocation. Keep CWD channel secret server-side. Existing generation wrappers have private UUIDs, and capability generation has a local ended flag; map each stable server resource to a stable per-view generation or add validated construction, never regenerate on each poll.

Concrete native casts blocking adapter substitution: SSHRemoteGitRuntime.swift and SSHUploadSession.swift require SSHRemoteCapabilityRuntimeCoordinator. Replace narrowly with the necessary protocol operation. TerminalClosePreflightingAdapter.preservesSessionOnApplicationExit defaults false; server-owned SSH must preserve on GUI quit. Existing process transition callbacks can keep native presentation synchronized without native process ownership.


## Managed terminal finalization integration gate

The reviewed Go connection checkpoint retains exited-terminal replay, matching existing server semantics. Native integration must add an exact-generation final close/reset operation distinct from disconnect. Disconnect ends SSH but keeps history; GUI quit/unmount only detaches. Explicit pane close/reset ends any remaining process, marks/removes the terminal and releases the emulator after exit and viewer detachment, while retaining the managed identity tombstone against generic recreation. Wire native close/reset to this operation and test repeated close, stale generation, retained exit replay and final resource release.

## Native cutover source map

Read-only Sol inspection after b76c4f5c. Preserve native presentation and replace ownership at existing registry/service seams.

- Connect: TerminalRuntimeBootstrap.swift currently builds GUI argv/environment around line424; TerminalRuntimeRegistry.swift:384 creates SSHOwnedConnection and a CWD secret synchronously. Branch before that path, asynchronously resolve ServerSSHService, and prepare the existing Ghostty viewer with LocalServerTerminalSession.ManagedResource. Reuse local server surface setup, not pendingSSHLaunch/native factory.
- Restore: persist the optional exact server/epoch/connection/terminal/process-generation reference in SSHTerminalPaneContext and both SessionPayloads.swift's sanitizer/private DTO and SessionRestoreRowDecoder.swift's validation. Keep immutable launch label/identity. Restoring an existing resource must not launch again or apply later profile edits.
- Projection: stable SSHProcessGeneration and SSHCapabilityConnectionGeneration per server resource, never regenerated on every poll. Add the managed resource at SSHRemoteCWDProcessBinding's seam; native viewers must not create/export server CWD secrets.
- Transports: Files already uses SSHRemoteFilesRuntimeManaging. SSHRemoteGitRuntime.swift's concrete coordinator cast should become the narrow existing gitTransport operation. Upload captures native SSHOwnedConnection identity; route registry uploadRemoteHome/listUploadRemoteFolder/uploadFile to accepted server jobs. TerminalRuntimeRegistry+ImagePaste.swift separately directly spawns uploads and must use the same server upload adapter.
- Close/reset: localServerSession preserves application-exit lifetime and managed terminate only retires a viewer. Explicit commitUserClose must call acknowledged exact-generation ssh.close; managed capability cleanup removes projections only. SessionStore.swift reset currently records only kind=terminal IDs before deleting all panes. Preserve managed cleanup references atomically before deleting SSH payloads; plain terminal ID cannot replace generation/epoch identity. Inspect the existing cleanup persistence codec before selecting a representation; avoid a new schema migration for transport.
- Profiles: make SSHProfileRuntimeLoader asynchronous, use the existing async connect action resolver, and convert CRUD/recovery/favorite dependencies at the existing action-dispatch seam. Replace production local-store injections in RuntimeLaunchBootstrap.swift and IbudoApp.swift. Import must retain ServerSSHImportPreview.operationID plus selection/risk acknowledgement, never reconstruct drafts for confirmation.
- Credentials: keep native Keychain/focus/revision checks and local management. Replace eligibility/delivery with the dedicated protected adapter, verify expected local server before retrieving bytes, and never use generic execute/exchange receipts for secrets.

Relevant suites: SessionSnapshotProjectionTests+SSHIdentity, SessionRestorePlannerTests+SSHIdentity, TerminalRuntimeRegistrySSHCapabilityLifecycleTests, SSHRemoteCWDProcessBindingSwiftPMTests, SSHRemoteFilesRuntimeSwiftPMTests, SSHRemoteGitTransportSwiftPMTests, SSHUploadSessionTests, SSHFileCopySessionTests, SSHImagePasteClipboardTests, SSHSecretInsertionRuntimeCompositionTests, SSHSecretInsertionProductionCompositionIntegrationTests and TerminalRuntimeClosePolicyTests. This map is source inspection, not runtime acceptance.

Reset persistence follow-up: no schema migration is needed. Existing session_reset_terminals has only an unrestricted id TEXT primary key; its consumers are SessionStore and LocalTerminalServer. Preserve raw local IDs and encode managed intents as deterministic versioned JSON under a reserved LF-containing prefix, for example `\nibudo-reset-v1:`. The Go terminal ID validators reject LF, so older cleanup cannot accidentally terminate a local terminal for a tagged entry. Decode complete managed identity from pane JSON and insert the intent inside the existing reset/delete transaction. Typed pending results retain the exact persisted key for acknowledgement; re-adoption compares complete resource identity. Unknown or malformed tagged intents remain pending with failure, never become ordinary IDs. Extend existing SessionResetCleanupSwiftPMTests for durable managed cleanup, exact acknowledgement, repeated reset/re-adoption and rollback. Source evidence: DatabaseMigration.swift's existing session_reset_terminals definition; SessionStore.reset; LocalTerminalServer cleanup. This is a representation change in existing storage, not a new schema or canonical store.
