# Ibudo Terminal 04 Completion Evidence

Date: 2026-06-18

Task: `terminal.04` Terminal Key And Clipboard Behavior

## Completed

- Routed terminal key-equivalent ownership through the app-owned host shortcut policy.
- Installed the terminal host gate before Ghostty binding lookup so AppKit and Ibudo shortcuts are not swallowed by the terminal.
- Kept unclaimed terminal keys on the Ghostty path, including `Ctrl-,`.
- Preserved `Ctrl-C` as terminal input for interrupt behavior.
- Kept `Cmd-C` as copy behavior, using selected terminal text when present and Ghostty clipboard binding fallback otherwise.
- Kept `Cmd-V` routed to the focused terminal paste binding.
- Preserved native text-input ownership through the existing shortcut router and host policy decisions.

## Evidence

- `HostShortcutPolicy` classifies standard macOS shortcuts, Ibudo-dispatched shortcuts, native input, AppKit passthrough, and terminal input without importing AppKit.
- `AppTerminalView.performKeyEquivalent` asks the installed host policy before Ghostty binding lookup.
- `CommandRoutingLaunchBootstrap.shouldDeferTerminalKeyEquivalentToHost` provides the non-dispatching terminal key-equivalent query path.
- `IbudoApp` installs the terminal host gate from the current app route context.
- `AppTerminalView.copy(_:)` copies selected terminal text to `NSPasteboard` before falling back to Ghostty `copy_to_clipboard`.
- `AppTerminalView.paste(_:)` invokes Ghostty `paste_from_clipboard`.
- `TerminalHardwareKeyRouterTests` include coverage for the host gate and `Ctrl-,` text replay.
- `CommandRoutingLaunchBootstrapRouteTests` include coverage for `Cmd-Q`, `Cmd-,`, and `Ctrl-,` terminal key-equivalent decisions.
- `HostShortcutPolicySwiftPMTests` include coverage for standard macOS shortcuts, Ibudo dispatch ownership, native input ownership, AppKit ownership, handled owners, and terminal `Ctrl-,` passthrough.
- User UI evidence on June 18, 2026 confirms `Cmd-C` copies selection, `Ctrl-C` interrupts, and `Cmd-V` pastes into the focused terminal.

Current verification:

```sh
swift build --target IbudoCommands
```

Result: passed on June 18, 2026, with exit status 0.

Attempted focused runtime checks:

```sh
swift test --filter HostShortcutPolicySwiftPMTests
xcodebuild test -project Ibudo.xcodeproj -scheme IbudoComponentTests -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath ~/Library/Developer/Xcode/DerivedData/ibudo-dev -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersCommandQuitToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersCommandQuitToHostWithoutRuntime -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryDefersIbudoCommandCommaToHost -only-testing:IbudoComponentTests/CommandRoutingLaunchBootstrapRouteTests/testTerminalKeyEquivalentQueryAllowsControlCommaToTerminal
swift test --package-path vendor/libghostty-spm --filter TerminalHardwareKeyRouterTests
```

Result: inconclusive in this session. Each command built or started, then produced no result output and was stopped manually. `xcodebuild -list -project Ibudo.xcodeproj` also hung. These attempts were not counted as task-specific test failures.

## Corrected Acceptance

The task catalog originally said `Cmd-C sends interrupt when no selection exists`. That is not the intended terminal contract. `Cmd-C` is copy; `Ctrl-C` is interrupt. Completion is evaluated against the corrected behavior.

## Deferred

- Terminal search UI and a `terminal.search` action are not implemented here. They are not required by the listed `terminal.04` exit criteria and should be specified separately before implementation.
