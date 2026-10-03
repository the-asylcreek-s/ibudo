# Manual SSH map and retirement assessment

Inspected on 2026-09-15 at `d532d02` (`fix(ssh): retain failed sessions with recovery controls`). This is a source-led assessment, not an approved removal plan. No application behavior changed during this investigation.

Follow-up: the user approved retirement and confirmed there are no manual panes to preserve. The [implementation plan](../plans/2026-09-15-manual-ssh-retirement.md) therefore removes manual mode completely without the staged legacy support proposed below. This map describes the pre-removal architecture.

## Finding

Manual Connect is a separate, ad-hoc launch mode. It is not a category of saved SSH profiles. A profile created through Create and a profile created through Import both use the saved-profile runtime.

The recent bootstrap, single-authentication, startup progress, warm-start and failure-recovery work makes saved profiles the better integrated path. It does not replace all manual functionality: manual terminals still honor native OpenSSH configuration, including features the saved-profile schema cannot represent.

Recommendation: retire new Manual Connect entrypoints in a staged change, while retaining existing manual-pane restoration initially. Treat native-config integration as a deliberate product capability being withdrawn. Replace the local-control launch route with a profile-based route before removing its manual counterpart. Full runtime deletion should follow an explicit persisted-pane transition; automatic lossless conversion is not currently justified.

## User-facing paths

| Path | Identity and behavior | Primary source |
| --- | --- | --- |
| SSH panel → Manual Connect | Host/User/Port dialog; creates a pane without creating a profile | `IbudoAppShell/SSH/SSHProfilesPanelView.swift:71`, `SSHPickerModels.swift:61` |
| Command search → Open New SSH Pane Modal | Same dialog | `IbudoCommands/BuiltInSSHActionDescriptors.swift:213` |
| `ssh.new_pane` action | Required host, optional user/port; creates manual identity | `IbudoCommands/SSH/SSHActionHandlers.swift:190` |
| Local-control action dispatch | Allows the two manual actions; does not currently allow `ssh.connect_profile` | `IbudoCommands/LocalControl/LocalControlAllowlist.swift:41` |
| Create → saved profile → Connect | Persists profile; launches profile UUID/revision/snapshot identity | `IbudoCore/SSH/SSHProfileEditingContracts.swift:90`, `SSHPaneLaunchIdentity.swift:127` |
| Import → selected saved profile → Connect | Imports supported values into standalone profile records | `IbudoStorage/SSH/SSHProfileStore.swift:77` |
| Plain `ssh host` typed inside a local shell | Documented as ordinary terminal SSH, without automatic Ibudo SSH-pane/helper promotion | `docs/architecture-decisions/07-ssh-architecture.md:13` |

The manual dialog exposes only host, user and port. The underlying `SSHHostIntent` also carries arbitrary requested `SSHOption` values; this is a model capability, not a field exposed by the current dialog/action schema. `configAlias` and `requestedHost` are stored but do not participate in argv construction. Host-key and agent policy enums currently have only the OpenSSH-default case.

`ssh.new_pane` itself is excluded from generic action search because it needs a payload. The modal action is searchable; profile search rows dispatch `ssh.connect_profile`. Existing assertions: `SwiftPMTests/IbudoCommandsSwiftPMTests/SSHActionSwiftPMTests.swift:49`; profile source: `IbudoCommands/RootSearch/SSHProfileRootSearchSource.swift:30`.

Older architecture documentation describes `ibudo ssh <host>`. This map verifies the current local-control action contract, not a separately shipped CLI implementation.

## Creation and ownership flow

1. `SSHProfilesPanelView` dispatches `ssh.open_new_pane_modal`.
2. `SSHActionHandlers` invokes the injected picker presentation closure. `IbudoApp`, `RuntimeLaunchInputs`, `RuntimeLaunchBootstrap`, `MainWindowView` and `AppShellView` carry picker state/presentation wiring.
3. `SSHPickerState` validates host and port and dispatches `ssh.new_pane`. The handler builds `SSHHostIntent`, validates it with `SSHArgvBuilder`, then invokes pane creation.
4. `CommandRoutingLaunchBootstrap+Actions.swift:194` routes through the selected workspace/tab owner. `WorkspaceTabStore+PaneCreation.swift:55` wraps host intent in `.manual` and enters shared SSH-pane/layout creation.
5. The registry allocates a fresh process generation and CWD channel. Both identities remain SSH terminal panes and use the same terminal hosting, pane ownership and remote-context infrastructure.

Picker-specific UI files are `IbudoAppShell/SSH/SSHPickerModels.swift` and `SSHPickerView.swift`. Presentation plumbing and action handlers are embedded in shared files; they are not candidates for wholesale deletion.

## Runtime comparison

| Concern | Manual Connect | Saved profile |
| --- | --- | --- |
| Interactive invocation | System SSH with native config active; optional user/port/options | `-F /dev/null`, explicit endpoint/identities/typed options |
| Authentication | Interactive terminal authenticates; helpers use independent noninteractive connections | Pane-owned authenticated master shared by terminal and helpers |
| Agent/default authentication | Supported | Supported; not a manual-only feature |
| Profile-linked secret insertion | No profile identity to resolve credentials | Profile-scoped credential resolution and insertion |
| Remote CWD activation | `SendEnv=IBUDO_REMOTE_CWD_CHANNEL`; existing path needs server AcceptEnv and shell hook | Session bootstrap activates integration without that server edit |
| Initial environment | Full CWD channel, including secret, in child-only environment | Session launcher receives locator; authenticated helper protocol supplies channel |
| Helper configuration | Freeze config graph, evaluate with native `ssh -G`, validate/revalidate | Typed profile contract; no ambient config snapshot |
| Verified integration reuse | Profile-only reuse is disabled | Enabled |
| Startup footer | Not shown | Per-step status and recovery controls |
| SSH exit 255 | Ordinary pane/tab exit policy | Retain output/surface and show recovery; suppress misleading Ghostty banner |
| Remote filesystem/tools | Shared capability layer, subject to manual helper restrictions | Same shared capability layer through owned connection |

Primary sources: `IbudoCore/SSH/SSHArgvBuilder.swift:18,51`; `IbudoTerminalRuntime/TerminalRuntimeRegistry.swift:391`; `TerminalRuntimeContracts.swift:105`; `SSH/SSHSessionLauncher.swift:5`; `SSH/TerminalRuntimeRegistry+SSHRemoteCapability.swift:321,391`; `Ibudo/TerminalRuntimeHostRendering.swift:23`; `Ibudo/TerminalExitRouter.swift:74,330`; `IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift:210`; `Ibudo/RuntimeComposition/SSHSecretInsertionRuntimeComposition.swift:242,344`.

The saved launcher waits for session bootstrap and has a bounded fallback to the login shell. The progress footer represents authenticated integration readiness, not simply whether SSH has printed a prompt.

### Manual helper lifecycle

The manual terminal starts independently. In parallel, `SSHCapabilityLaunchResolver.swift:419` captures the user's and system OpenSSH configs plus Includes using `SSHManualConfigGraphSnapshot`. It evaluates the frozen graph with `ssh -G` and creates a generation-bound launch contract.

Helper invocations apply noninteractive restrictions, including BatchMode, disabled proxy/forwarding/multiplexing/local-command behavior (`SSHCapabilityArgvBuilder.swift:37`). The shared bootstrap installs/probes the helper and integration, starts capability/filesystem transports, and configures authenticated CWD/tool ingress (`SSHRemoteCapabilityStore.swift:188,224`; `SSHRemoteCapabilityProtocolTransport.swift:246,273`).

Source/environment changes invalidate the contract; spawn authorization revalidates it. Snapshot leases keep captured files alive until their processes release them (`SSHManualConfigGraphSnapshot.swift:138,159`; `SSHCapabilityLaunchResolver.swift:187`). This machinery exists to keep independent helper connections aligned with a native-config terminal.

Helper retry is shared: it replaces a failed/degraded capability generation while the terminal generation is launching/running. It does not reconnect the interactive terminal. End-of-session clears CWD/tools and ends helper generation; saved profiles additionally close the owned master (`TerminalRuntimeRegistry+SSHRemoteCapability.swift:781,810`).

### Native configuration is the remaining capability gap

Manual interactive SSH does not disable native configuration. Aliases, Includes, Match rules, ProxyJump/ProxyCommand, canonicalization, forwarding and other configured OpenSSH options can therefore influence that terminal. The saved-profile schema has no corresponding general-purpose native-config or jump/proxy/forwarding fields.

This does **not** mean all those connections have working manual remote services:

- Effective proxies and canonicalization refuse helper resolution.
- Config capture rejects dynamic Match criteria such as exec, localnetwork, canonical and command. It permits supported stable criteria such as host, originalhost, user, localuser, tagged, all and final.
- Dynamic Include tokens `%C/%h/%j/%k/%p/%r` refuse capture; supported static expansion, environment, tilde and globs are handled.
- Capture scans the graph without interpreting Host/Match conditions, so an unsupported construct in an inactive branch can still refuse helper setup.

These restrictions affect enhanced services, not the separately launched interactive terminal. Sources: `SSHCapabilityLaunchResolver.swift:462`; `SSHManualConfigGraphSnapshot.swift:520,675`.

Typing SSH in a normal shell remains an escape hatch for native-config terminal access, but is not a replacement for an Ibudo-managed pane with remote files/tools and persisted SSH identity.

## Import does not close the gap

The importer previews an OpenSSH file, presents candidates, then transactionally creates selected profiles with fresh IDs/timestamps. Imported values are standalone records with provenance, not live references to aliases.

Supported directives are HostName, User, Port, IdentityFile, IdentitiesOnly, AddKeysToAgent, SetEnv, PermitLocalCommand and LocalCommand. The last five are the typed profile options beyond endpoint/authentication. LocalCommand receives a warning and requires PermitLocalCommand=yes. Unsupported directives reject the affected host.

The importer accepts literal single-host selectors. Wildcards, negated/multiple selectors, global dependencies, Match rules, unsupported expansions and duplicate nonadditive directives can make entries unimportable. Includes have ordered glob handling and bounded traversal; failed dependencies reject affected occurrences. IdentityFile and SetEnv are additive. Thus import cannot be assumed to convert every working manual alias.

Sources: `IbudoServices/SSH/OpenSSHConfigImporter.swift:147,202,219,337,355,365,374,471,546,568`; `IbudoCore/SSH/SSHProfileContracts.swift:202`; `SSHImportContracts.swift:67`; `Ibudo/SSHImportCoordinator.swift`; `IbudoStorage/SSH/SSHProfileStore.swift:77`.

## Persistence and compatibility

Manual panes persist in session-pane JSON, separately from the normalized `ssh_profiles` tables. The current identity encoding contains `launchIdentity.kind = manual` and `hostIntent`. Two decoders also accept the older context containing only `hostIntent` and promote it to `.manual`.

Session sanitation keeps launch identity, label, requested CWD, title and startup intent while discarding live process/helper state. Restore validates the stored identity with the argv builder and starts a fresh connection according to restore policy.

Deleting `.manual` decoding would not convert those panes into profiles. The current failure path retains an unavailable SSH pane and records `invalid_ssh_terminal_context`. Hiding the creation UI avoids this break only while legacy decoding **and runtime launch support** remain.

Sources: `IbudoCore/SSH/SSHTerminalPaneContracts.swift:195`; `Ibudo/SessionPayloads.swift:363,400,565`; `SessionSnapshotProjection.swift:120,191`; `SessionRestoreRowDecoder.swift:280,335`; `SessionRestorePlanner.swift:161`; `IbudoStorage/Session/SessionStore.swift:153`; `IbudoStorage/SSH/SSHProfileMigration.swift:4`.

The map does not establish how many current users have manual panes or which native configurations they depend on. No live user database/config inventory was performed.

## Removal surface

| Area | Manual-specific work | Shared pieces to preserve |
| --- | --- | --- |
| UI | Picker models/view, panel button, sheet/state injection | Profile panel, create/edit/import/search |
| Commands | Modal/new-pane descriptors, host payload handling and injected callbacks | Profile connect/mutation actions, workspace routing |
| Local control | Manual action allowlist and dispatch targeting; provide a replacement first | Generic control protocol and authorization |
| Pane creation | Host-intent convenience overloads | Identity-based pane/layout creation |
| Core model | Manual case, host intent/options/policies, compatibility constructors/decoders | Profile snapshots, SSH pane context, generations, remote locations/CWD reducer |
| Runtime | Manual argv/environment/resolution branches; config graph snapshot and leases | Owned connection, launcher, helper bootstrap/protocol, filesystem/tools |
| Persistence | Legacy identity transition and `ssh.new_pane` mutation registration | Session restoration and saved-profile storage |
| Credential routing | Manual identity mapping/unavailable branch | Profile credential handling |
| Recovery | Remove obsolete manual exception assertions only with behavior retirement | Saved failure retention, native callbacks, reconnect and close policy |
| Documentation | Reconcile ADRs 07/29/32/34 and manual setup guidance | Historical decision context; current profile architecture |

Specific routing files: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Actions.swift`, `RuntimeLaunchInputs.swift`, `Ibudo/RuntimeLaunchBootstrap.swift`, `Ibudo/IbudoApp.swift`, `IbudoAppShell/Windowing/MainWindowView.swift`, `AppChrome/AppShellView.swift`, `Ibudo/LocalControl/LocalControlDispatchBridge.swift:202`, `Ibudo/SessionPersistenceCoordinator.swift:694`, `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+PaneCreation.swift:55,304`.

The clearest entire manual-only production file in the runtime is `IbudoTerminalRuntime/SSH/SSHManualConfigGraphSnapshot.swift`. Most other behavior lives in shared files. Broad deletion by name or `.manual` search is unsafe: unrelated Git/port refresh enums also use that case name.

### Test ownership

- Picker/action entrypoints: `IbudoTests/AppShellSSHPickerTests.swift`, manual cases in `SwiftPMTests/IbudoCommandsSwiftPMTests/SSHActionSwiftPMTests.swift`, and `IbudoTests/RuntimeLaunchBootstrapTests+RuntimeSetup.swift`.
- Manual-only runtime suites: `SSHManualStableMatchParitySwiftPMTests.swift`, `SSHManualConfigCRLFSwiftPMTests.swift`, `SSHManualConfigGraphProcessLeaseSwiftPMTests.swift`, and `IbudoTests/SSHRemoteCapabilityConfigRaceOpenSSHAcceptanceTests.swift`.
- `SSHManualConfigGraphSwiftPMTests.swift` also contains profile skip-evaluation/minimal-environment coverage. Preserve that coverage if the manual suite is retired.
- `SSHArgvBuilderSwiftPMTests.swift`, `SSHPaneLaunchIdentitySwiftPMTests.swift` and `IbudoTests/SessionRestorePlannerTests+SSHIdentity.swift` mix shared/profile/manual behavior. Keep profile and compatibility assertions where applicable.
- `SSHRemoteFilesOpenSSHAcceptanceTests.swift` uses manual fixtures to test a shared capability. Convert fixtures if needed; do not delete remote-files coverage because its launch fixture is manual.
- `TerminalRuntimeClosePolicyTests+SSHFailure.swift:64` explicitly covers manual exit 255 closing versus profile failure retention.

Tests were inspected for the map, not rerun as proof of manual behavior. The preceding recovery commit had fresh targeted runtime tests and file-length lint; that verification is separate from this assessment.

## Adjacent stale UX

Saved-profile rows still expose “View Remote Cwd Setup Guide…” (`SSHProfilesPanelView.swift:282`). Its action resolves a saved profile (`IbudoCommands/SSH/SSHProfileActionHandlers.swift:313`) but the guide instructs editing sshd AcceptEnv and shell startup files (`IbudoCore/SSH/SSHRemoteCWDSetupGuide.swift:52,65`).

Those are the older environment-based setup steps, not prerequisites for the new saved-profile bootstrap path. Correct or retire this saved-profile guidance as part of the product cleanup. Do not delete the shared shell integration or authenticated CWD transport along with the guide.

## Proposed sequence, not yet implemented

1. Make saved profiles the sole new managed-SSH entrypoint: retire the manual button/search action, replace local-control launch support, and correct the obsolete setup guide.
2. Preserve existing manual panes for restore. Explain the limitation when moving an unsupported native-config connection to a profile; do not silently drop configuration semantics.
3. Define the final transition for persisted manual panes, then remove the manual runtime/config-snapshot machinery and its exclusive tests. Retain shared coverage and update project membership when files are removed.

This simplifies new usage immediately, but only the third step removes the second runtime implementation. Native-config parity would require additional product work; it is not a consequence of the bootstrap already implemented.

## Supersession: native configuration gap (2026-09-29)

This map captured the pre-retirement manual/profile distinction. Manual Connect
has since been removed. Its claim that saved profiles cannot use native OpenSSH
configuration or `ProxyCommand` is also outdated: the initial saved-profile master
and interactive session now read normal configuration, and `ProxyCommand` is typed
in the editor. The static importer remains a bounded, nonexecuting preview, so its
supported directives are still narrower than what OpenSSH may evaluate at Connect
time. See [ADR 29](../architecture-decisions/29-ssh-profile-storage-and-import.md#supersession-normal-openssh-configuration-on-connect-2026-09-29).
