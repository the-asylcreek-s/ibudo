# Ibudo Terminal 01 Design

Date: 2026-06-13

Task: `terminal.01: libghostty Integration Decision And Build Path`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The remaining ambiguity is technical: how Ibudo should build, link, configure, and update libghostty without letting Ghostty-specific risk leak into app shell, pane runtime, commands, storage, or future terminal lifecycle work.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `terminal.01`, `terminal.02`, and `terminal.03` scope.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed prerequisites and currently unimplemented terminal tasks.
- `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md` for native ownership and libghostty as the terminal renderer.
- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md` and completion evidence for module boundaries.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`, `panes-layout.03`, and `panes-layout.04` evidence for pane identity, focus, lifecycle, and operations already available to route through later.
- `docs/architecture-decisions/06-terminal-shell-integration.md` and `18-pane-identity-titles-indexes-and-terminal-metadata.md` for terminal lifecycle, cwd, title, focus, environment, and metadata rules.
- `docs/architecture-decisions/23-testing-strategy.md` for terminal runtime acceptance evidence.
- Local references in `Documents/{cmux,macterm,muxy,ghostty,zed,warp,t3code}` for Ghostty build artifacts, resource layout, fork risk, terminal backend boundaries, typed settings, and contract-first runtime state.

## Decision

Implement `terminal.01` as a buildable terminal-runtime boundary, not as terminal pane lifecycle.

`IbudoTerminalRuntime` should become a real target with real policy/status code and tests. It should compile in a deterministic stub mode by default, and it should document the path for an artifact-backed `GhosttyKit` adapter. The app shell should keep rendering existing terminal placeholders, and existing terminal actions should continue to report `missing_terminal_runtime` until `terminal.02` wires pane lifecycle to a real runtime.

This satisfies the catalog requirement that a minimal surface can be compiled or stubbed behind a clear boundary, while avoiding speculative libghostty wiring before pane-owned surface lifecycle is implemented.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Build Ghostty from upstream source as part of every Ibudo app build | Rejected | It would make normal Xcode builds depend on Zig and Ghostty build graph churn. Ghostty source remains the artifact source, not the default app build path. |
| Use a pinned `GhosttyKit.xcframework` artifact with a deterministic stub fallback | Selected | It matches local Swift/AppKit references, keeps app builds fast, allows checksum-pinned updates, and lets Ibudo compile when the artifact is absent. |
| Copy cmux fork-only APIs into Ibudo's assumptions | Rejected | cmux's fork notes show that fork APIs are expensive to carry. Ibudo should isolate fork risk until runtime evidence proves an upstream gap. |

## Module Boundary

`IbudoTerminalRuntime` owns the Ghostty/libghostty integration boundary:

- artifact/linkage status
- bundled Ghostty resource policy
- Ghostty config import policy
- terminal runtime capability reporting
- future terminal surface adapter and registry keyed by `PaneContentID`

It may depend on `IbudoCore`, `Foundation`, AppKit-layer types needed for terminal hosts, and libghostty/GhosttyKit inside the adapter. It must not depend on `IbudoAppShell`, `IbudoCommands`, `IbudoStorage`, SQLite, WebKit, or SwiftUI view code.

Existing modules keep their current responsibilities:

| Module | `terminal.01` role |
| --- | --- |
| `IbudoCore` | Shared IDs, pane kinds, module-boundary descriptors, terminal-facing value contracts if they must be referenced outside terminal runtime. |
| `IbudoPaneRuntime` | Continues to own pane content records, focus, lifecycle traces, and placeholder terminal pane identity. |
| `IbudoCommands` | Keeps terminal actions registered but unavailable until a real terminal runtime handler exists. |
| `IbudoStorage` | Continues to own Ibudo TOML loading. It does not parse Ghostty config in this task. |
| `IbudoDiagnostics` | Provides existing trace/event contracts that later terminal lifecycle can use. |
| `IbudoAppShell` | Continues to render placeholder pane content. It must not import GhosttyKit. |
| `Ibudo` | Later app composition point for wiring terminal runtime into pane lifecycle. |

`ModuleBoundaryDescriptor` should be updated when the target is added so `IbudoTerminalRuntime` is no longer only a future boundary. The descriptor should make libghostty allowed only for the terminal runtime boundary.

## Build And Artifact Policy

The default app build must not fetch dependencies from the network.

`terminal.01` should define a pinned artifact path and lock format for a future artifact-backed build:

```text
vendor/ghostty/GhosttyKit.xcframework
vendor/ghostty/resources/ghostty
vendor/ghostty/resources/terminfo
vendor/ghostty/GhosttyKit.lock
```

The binary artifact and resources should be gitignored. The lock file should be committed and include:

- upstream Ghostty SHA
- fork SHA when a fork is used
- artifact URL or local build source
- xcframework checksum
- resources checksum
- supported macOS architectures
- generated command
- update date
- removal condition for any fork-only patch

Artifact setup should verify checksum and expected version, not only file presence. Symlinked artifacts should be rejected because they can silently go stale.

Bundled resources must mirror Ghostty's expected app layout:

```text
Contents/Resources/ghostty
Contents/Resources/terminfo
```

`GHOSTTY_RESOURCES_DIR` should point at the bundled `ghostty` directory. Ibudo should not set `TERMINFO` directly; Ghostty derives it from the resources directory.

The spec distinguishes `libghostty-vt` from the macOS Ghostty surface library. `libghostty-vt` is not enough for Ibudo's native terminal pane surface.

## Fork Policy

Ibudo is upstream-first.

`terminal.01` should not require fork-only Ghostty APIs. A fork may be introduced later only when runtime evidence shows that upstream cannot satisfy an Ibudo terminal requirement.

If a fork becomes necessary:

- Fork-only APIs stay inside `IbudoTerminalRuntime/GhosttyAdapter`.
- `IbudoCore`, `IbudoPaneRuntime`, `IbudoAppShell`, `IbudoCommands`, and `IbudoStorage` must not reference fork-specific names.
- A capability object reports which Ghostty features are available.
- The lock file records patch purpose, upstream base SHA, fork SHA, conflict notes, verification commands, and the condition for deleting the patch.
- The fallback stub remains available when the artifact is absent or invalid.

## Ghostty Config Import Boundary

`terminal.01` documents the boundary. `terminal.03` applies the full config sandwich.

The agreed future precedence remains:

```text
Ibudo defaults
imported Ghostty config
Ibudo TOML config
pane-specific overrides
app-required runtime overrides
```

For `terminal.01`, implement only value contracts and validation needed to describe the import path:

- Ghostty config path comes from `IbudoConfig.ghostty.configPath`.
- `IbudoConfig.ghostty.readUserConfig` controls whether the user Ghostty config is considered.
- Missing or unreadable Ghostty config degrades to Ibudo defaults and a diagnostic status.
- Ghostty-owned options include font, theme/colors, cursor, and shell integration settings where supported.
- Ibudo-owned options include window behavior, tabs, splits, keymaps, app chrome, pane identity, and sidebar behavior.
- App-required runtime overrides are documented but not fully applied until terminal lifecycle/config tasks need them.

Ghostty config should be read at launch and on explicit reload only. Continuous file watching is out of scope.

## Stub And Minimal Surface Boundary

`IbudoTerminalRuntime` should expose a small adapter boundary:

```text
TerminalRuntimeAdapter
  integrationStatus()
  resourceStatus()
  configImportStatus(policy)
  makeSurfaceHost(request)
```

The default stub adapter returns explicit unavailable statuses such as:

```text
ghostty_artifact_missing
ghostty_resources_missing
ghostty_config_unreadable
terminal_surface_stubbed
```

The stub must not spawn shells, own PTYs, write input, fake cwd/title signals, or report a running terminal. It exists to keep the dependency boundary and app behavior honest.

If a valid artifact is present, an artifact-backed smoke adapter may compile and link against GhosttyKit. For `terminal.01`, that adapter may prove linkage and resource discovery without creating user-visible terminal lifecycle behavior.

## Route Through Completed Work

`terminal.01` should route through completed foundations without expanding their behavior:

- Use `PaneContentID` as the future runtime registry key.
- Use `PaneKind.terminal` and `.sshTerminal` only as terminal-like classification. SSH runtime remains later work.
- Preserve `WorkspaceTabStore` focus and lifecycle ownership.
- Preserve pane operations from shortcuts, palette, menus, and visible controls.
- Preserve command routing behavior where unclaimed terminal keys pass through only when terminal focus/runtime exists later.
- Preserve config ownership in `IbudoStorage`.
- Preserve runtime trace/event ownership in diagnostics; terminal-specific producers can be added later.

## Exclusions

`terminal.01` must not add:

- local shell creation
- PTY lifecycle
- pane-owned `NSView` lifecycle
- shell exit behavior
- cwd/title/focus metadata handling
- terminal key or clipboard behavior
- terminal search
- composer paste
- SSH terminal behavior
- process restore or scrollback restore
- Ghostty config GUI
- continuous config watching
- terminal action handlers beyond unavailable status

These belong to `terminal.02`, `terminal.03`, `terminal.04`, `terminal.05`, `ssh.02`, or composer tasks.

## Testing And Evidence

Implementation evidence should include:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-terminal-01-derived CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Focused tests should cover:

- `IbudoTerminalRuntime` target compiles.
- Module-boundary descriptors allow libghostty only inside terminal runtime.
- Stub adapter reports unavailable linkage without spawning a shell.
- Artifact manifest parsing rejects missing checksum, mismatched checksum, and stale version.
- Resource layout policy requires sibling `ghostty` and `terminfo` directories.
- Config import policy preserves Ghostty-owned and Ibudo-owned option boundaries.
- Existing terminal actions remain unavailable with `missing_terminal_runtime`.
- Existing pane, command, storage, diagnostics, and app-shell tests continue to pass.

If a GhosttyKit artifact is available, add a separate smoke test or build setting that proves link/resource discovery. The main suite must still pass without the artifact.

## Exit Criteria Mapping

| Catalog criterion | Design answer |
| --- | --- |
| libghostty integration path is documented | Pinned artifact path, lock format, resource layout, setup constraints, and upstream source role are defined. |
| A minimal terminal surface can be compiled or stubbed behind a clear boundary | `IbudoTerminalRuntime` provides a stub adapter by default and an artifact-backed smoke path when available. |
| Fork or upstream dependency policy is explicit | Upstream-first; fork-only APIs are isolated inside the terminal runtime adapter and require evidence plus manifest metadata. |
| Ghostty config import boundary is documented | `IbudoStorage` owns Ibudo TOML; terminal runtime owns Ghostty import policy; full config application is deferred to `terminal.03`. |

## Completion Tracker

This design is the completion artifact for `terminal.01`. Implementation starts in `terminal.02`, where the terminal runtime boundary becomes executable pane lifecycle.
