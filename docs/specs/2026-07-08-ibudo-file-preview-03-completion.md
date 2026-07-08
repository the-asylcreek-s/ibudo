# Ibudo file-preview.03 Completion

Date: 2026-07-08

Task: `file-preview.03` File Tree Panel Foundation

## Scope Completed

- Added the local Files right-sidebar foundation for the selected workspace
  tab's last focused terminal-like local cwd.
- Added `IbudoCore/FileTree` contracts and policy for local roots, entries,
  filters, expansion, selection, request identity, bounded results, and
  lexical path validation.
- Added `IbudoServices/FileTree` directory listing with sorted, filtered,
  async local filesystem reads, 2,000-row caps, limited-state metadata, and
  diagnostics.
- Added app runtime state in `Ibudo/FileTree` so file-tree models are scoped to
  workspace tabs, generation-check stale listing results, preserve visible
  selection where possible, and expose explicit unavailable/failure states.
- Added the Files panel UI in `IbudoAppShell/FileTree` with loading, empty,
  unavailable, failed, limited, and loaded states.
- Wired the Files sidebar mode through app chrome/sidebar plumbing, including
  the status-bar/sidebar toggle route.
- Added action-registry-backed file-tree actions for open preview, refresh,
  copy path, copy relative path, reveal in Finder, open externally, dotfile
  toggle, and noise-filter toggle.
- Kept `file_tree.open_preview` as the preview opener and routed file opens
  through the existing file-preview action path.
- Added nvim open routing from the file tree where trusted nvim context is
  available.
- Added session/restore behavior for sidebar Files mode without persisting
  file-tree entries or UI runtime state.

## Boundary Held

- Local-only scope: SSH and remote contexts show explicit remote-unavailable
  state and do not call local file APIs.
- No file watching, file indexing, search records, Git badges, composer chips,
  terminal path linkification, remote file tree, SFTP reads, helper RPC, or
  remote preview behavior.
- No mutating file manager actions such as create, rename, delete, move, copy
  file, paste, or open terminal here.
- No storage schema or session payload change for persisted file-tree entries.
- Manual UI verification remains user-owned; this document does not claim
  manual visual or interaction signoff.

## Accepted Follow-up Fixes

- Removed row-level action buttons from the tree rows to keep the panel quieter
  and action behavior command-backed.
- Added the status-bar route to toggle the Files sidebar mode.
- Changed file-row activation to open previews on single click.
- Added file-tree-to-nvim open behavior for trusted nvim contexts.
- Fixed keyboard navigation regressions found during review:
  - Up/Down selection now routes through the runtime selection closure.
  - Right is a no-op for already-expanded directories.
  - Left selects the nearest visible parent when the current row cannot
    collapse.

## Evidence Map

- Design: `docs/specs/2026-07-08-ibudo-file-preview-03-design.md`.
- Plan: `docs/plans/2026-07-08-ibudo-file-preview-03.md`.
- Core contracts and policy: `IbudoCore/FileTree/`.
- Local listing service and diagnostics: `IbudoServices/FileTree/`.
- Command descriptors and handlers: `IbudoCommands/FileTree/`.
- App runtime and external actions: `Ibudo/FileTree/`.
- App-shell panel and model: `IbudoAppShell/FileTree/`.
- Runtime/bootstrap coverage: `IbudoTests/RuntimeLaunchBootstrapFileTreeTests.swift`.
- App-shell panel coverage: `IbudoTests/FileTreePanelViewTests.swift`.
- SwiftPM coverage: `SwiftPMTests/IbudoCoreSwiftPMTests/FileTree*`,
  `SwiftPMTests/IbudoServicesSwiftPMTests/*FileTree*`, and
  `SwiftPMTests/IbudoCommandsSwiftPMTests/*FileTree*`.

## Recorded Verification

Implementation-thread evidence after the keyboard fixes:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/FileTreePanelViewTests
```

Result: passed 11 XCTest tests. This covered Files panel states, exact action
request IDs/payloads, row activation, limited-state display, and keyboard
selection/expansion behavior.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFilePreviewTests
```

Result: passed 23 XCTest tests. This guarded the existing file-preview open path
that `file_tree.open_preview` still uses.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapFileTreeTests
```

Result: passed 38 XCTest tests. This covered root following, remote-unavailable
state, stale result rejection, action dispatch wiring, filter toggles, listing
diagnostics, and observability.

```sh
just build-debug-app
```

Result: passed and rebuilt `IbudoDebug.app`.

```sh
git diff --check
```

Result: clean.

The implementation run also recorded SwiftPM file-tree validation and a scoped
non-goal scan:

```sh
rg -n "FSEvent|FileWatcher|DispatchSourceFileSystemObject|fs\.list|SFTP|file_tree\.(create|mkdir|rename|delete|move|copy_file|paste|insert_path|open_terminal)|git_status|composer_chip|OSC|cmd_click" \
  Ibudo/FileTree IbudoAppShell/FileTree IbudoCore/FileTree IbudoServices/FileTree IbudoCommands/FileTree \
  SwiftPMTests/IbudoCoreSwiftPMTests/FileTree* \
  SwiftPMTests/IbudoServicesSwiftPMTests/*FileTree* \
  SwiftPMTests/IbudoCommandsSwiftPMTests/*FileTree* \
  IbudoTests/*FileTree*
```

Result: no matches.

Post-merge verification after integrating `origin/main`:

```sh
just build-debug-app
```

Result: passed with `** BUILD SUCCEEDED **`.

## Shipped Commits

- `0ca6b459 feat(file-preview): add local file tree panel foundation`
- `8b4a69fe fix(file-preview): remove file tree row actions`
- `73a1ad69 fix(file-preview): toggle files sidebar from status bar`
- `3b6ab95f fix(file-preview): open file tree rows on single click`
- `3451ad04 feat(file-tree): add nvim open actions`

## Tracker Scope

Only `file-preview.03` is complete. `file-preview.04`, `file-preview.05`,
`file-preview.06`, remote file tree support, file watching, local search/index,
mutating file-manager operations, Git file badges, and Composer file chips
remain out of scope.
