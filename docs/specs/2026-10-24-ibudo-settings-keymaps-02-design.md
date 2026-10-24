# Settings surface and config editing

Date: 2026-10-24
Task: `settings-keymaps.02`
Status: Approved for implementation on 2026-10-24

## Purpose and boundary

Add an app-wide native Settings window for supported Ibudo TOML settings, editable source-file access, and configuration diagnostics. Keep `config.toml` and `keymap.jsonc` authoritative. Use the existing configuration loader, validation, fallback, and explicit reload paths.

The user supplied a settings-window screenshot as the visual reference and confirmed that this task should wire up live opacity and glass controls. The screenshot establishes the sidebar and grouped-form composition. It does not introduce its server, theme gallery, tab layout, integrations, or other preferences into Ibudo.

This specification covers behavior and ownership, not implementation sequencing. No application code or task-completion status changes are part of this brainstorming session.

## Existing contracts and evidence

- [Task catalog](2026-06-02-ibudo-task-catalog.md) defines the five exit criteria and excludes rich keybinding editing, shortcut recording, conflict UI, watchers, and new Ghostty config-refresh work.
- [Completion tracker](2026-06-02-ibudo-task-completion.md) marks `settings-keymaps.01` and `app-shell.02` complete. Command routing, the command palette, terminal configuration, leader shortcuts, workspace windows, and Activity diagnostics are also already implemented.
- [Configuration design](2026-06-03-ibudo-settings-keymaps-01-design.md), its [plan](../plans/2026-06-03-ibudo-settings-keymaps-01.md), and [completion evidence](2026-06-03-ibudo-settings-keymaps-01-completion.md) establish editable files, independent config/keymap fallback, and explicit reload.
- [ADR 11](../architecture-decisions/11-settings-config-and-theme-architecture.md) assigns app settings to TOML, opacity and glass to Ibudo, and terminal styling to Ghostty. It requires immediate appearance feedback and persistence when an opacity drag ends.
- [ADR 12](../architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md) and [leader completion evidence](2026-06-22-ibudo-settings-keymaps-05-completion.md) establish shortcut ownership, native text editing, and the existing Settings context.
- [Terminal configuration design](2026-06-16-ibudo-terminal-03-design.md) establishes source-presence semantics, Ghostty inheritance, explicit reload, and preservation of live terminal handles.
- [Activity diagnostics design](2026-10-07-ibudo-activity-diagnostics-03-design.md) establishes app-wide history and the existing diagnostics sidebar.

Current code has several constraints that the implementation must address:

| Observation | Evidence and implication |
| --- | --- |
| `settings.open` is registered but unavailable. | `IbudoCommands/BuiltInShellActionDescriptors.swift`. Enable and route this action rather than adding a competing command. |
| Many parsed settings have no production consumer. | `IbudoStorage/Configuration/IbudoConfigLoader.swift`. Parsing a key does not justify a working control. The supported inventory below is explicit. |
| Appearance uses hardcoded opacity `0.35` and regular glass. Config defaults specify `0.5`. | `IbudoAppShell/Theme/IbudoTheme.swift` and `IbudoStorage/Configuration/IbudoConfig.swift`. Live opacity/glass need a shared appearance owner; merely saving TOML is insufficient. |
| Terminal reload keeps its own configuration snapshot and only updates terminals. | `Ibudo/TerminalConfigReloadCoordinator.swift`. Settings must not treat this as a general application reload. |
| Runtime and shortcut routing retain startup snapshots. | `Ibudo/Runtime/IbudoRuntime.swift` and `Ibudo/CommandRoutingLaunchBootstrap.swift`. Distinguish loaded configuration from settings still active until restart. |
| The parser loses formatting and the template writer only creates missing files. | `IbudoStorage/Configuration/SimpleTomlParser.swift` and `ConfigurationTemplateWriter.swift`. Neither is a safe general-purpose GUI save operation. |
| Terminal inheritance depends on whether a key exists. | `Ibudo/TerminalConfigRuntimeBridge.swift` and `SwiftPMTests/IbudoConfigurationSwiftPMTests/TerminalConfigSourcePresenceSwiftPMTests.swift`. Saving an unrelated field must not materialize terminal defaults. |

## Window and navigation

Present one floating Settings panel for the app, shared across workspace windows. The user requested this presentation during implementation. Use AppKit `NSPanel` at the floating level, above Ibudo's ordinary windows, and hide it when the app deactivates. It accepts keyboard focus for native editing but does not become the app's main workspace window. Opening Settings again brings that panel forward. Settings is not a workspace tab, pane, or modal sheet and does not enter workspace session persistence.

Provide an Ibudo app-menu `Settings…` item routed through `settings.open`, the existing default Command-Comma binding, and the existing command palette. Keep menu shortcut display and dispatch consistent with the established routing policy. Settings must remain reachable through the app menu when no workspace window is open.

Use the supplied reference's persistent left sidebar, clear selected row, category title, and grouped controls on the right. Use native window chrome and controls with Ibudo's existing visual language. Preserve readable contrast at every supported opacity and glass setting. Let content scroll and the window resize without clipping paths, labels, or validation feedback.

The user's implementation feedback clarified that the sidebar and header must use the native System Settings structure: a full-height sidebar behind the traffic lights, native search and icon rows, and a detail-aligned unified toolbar. Use AppKit's `NSSplitViewController` sidebar item, `.fullSizeContentView`, and `NSToolbar` with a tracking separator; retain SwiftUI for the settings form. Back/forward controls navigate actual in-memory category history. Do not duplicate the toolbar title in the form or paint an imitation titlebar. Apple documents this composition in [Adopt the new look of macOS](https://developer.apple.com/videos/play/wwdc2020/10104/). SwiftUI toolbar bridging is also supported, but this panel gives AppKit ownership of its split layout and chrome.

Further visual feedback requires a native grouped `Form` with compact rows: labels on the leading side and controls on the trailing side, using `Section` and `LabeledContent` where needed. Related controls share a group instead of each occupying a tall card. Preserve draft validation, inheritance, and application timing without repeating large blocks of help. The native titlebar must blur scrolling content beneath it using the form's seamless scrolling appearance and the system's default edge treatment. Back/Forward share a native momentary segmented toolbar control, including the system-drawn segment divider.

Categories:

1. Interface
2. Terminal
3. Browser
4. Shortcuts
5. Startup & Storage
6. Files & Diagnostics

Open Interface initially. Remember the selected category while the app runs. A new persistence mechanism for navigation state is unnecessary.

Include a Search Settings field above the sidebar. Search the fixed control inventory by label, description, and TOML key. Show matching settings grouped by category; selecting a result reveals its control. Show an explicit empty state. Clearing search returns to the prior category. A local string filter is sufficient; no search service, indexing, or fuzzy-search infrastructure is needed.

Native text fields retain selection, clipboard, undo, navigation, and IME behavior. Settings focus must not dispatch terminal or workspace editing shortcuts to the last active pane. Closing Settings returns focus to the prior window when it still exists. Command-W closes Settings through native window behavior.

## Supported controls and application timing

Use the loader's existing enums and validation ranges. Do not duplicate or expand accepted values in the UI. Display whether an editable value is explicitly configured or inherited/defaulted where that distinction affects behavior.

| Category | TOML keys | Controls and effect |
| --- | --- | --- |
| Interface | `appearance.background_opacity` | Opacity slider and readable percentage. Preview across existing app windows during dragging; persist on release. Loaded config applies at startup and explicit reload. |
| Interface | `appearance.background_glass` | Off, Regular, Clear selector. Apply live and persist on selection. |
| Terminal | `ghostty.config_path`, `ghostty.read_user_config` | Path field and toggle. Save through config reload, then reuse the completed terminal reload path for existing supported local terminals. |
| Terminal | `terminal.profile.global.font_family`, `font_size`, `shell_integration` | Optional explicit overrides. Each has a Use Ghostty/default action that removes that key. Reuse existing local terminal reload. |
| Terminal | `terminal.when_last_pane_exits` | Existing policy enum. Mark Requires restart because current lifecycle consumers are constructed at startup. |
| Browser | `browser.default_search_engine`, `browser.pull_request_open_destination` | Existing enum selectors. Mark Requires restart; do not rebuild browser or GitHub services in this task. |
| Shortcuts | `keymap.leader`, `keymap.leader_timeout_ms` | Validated textual shortcut and numeric timeout fields. Mark Requires restart. Include the JSONC source-file action; no shortcut recorder or action-binding table. |
| Startup & Storage | `session.restore_on_startup` | Existing restore policy. Label Applies on next app launch. Saving must not start a restore operation. |
| Startup & Storage | `storage.github_cache_ttl_minutes`, `storage.runtime_log_retention_days` | Numeric controls with units. Mark Requires restart; do not rebuild services or immediately purge stored data. |

The local-terminal reload path does not establish live SSH terminal refresh. Do not promise it for existing SSH sessions. Explain that terminal changes outside the supported local reload path require an app restart in this task. Shell-integration changes also cannot retroactively rerun a shell's startup scripts.

Keep loaded values and currently applied values distinguishable for restart-bound settings. Show a pending-restart indicator only while they differ, and clear it if the user restores the active value. A successful save means the file was written and reloaded, not that every running subsystem changed.

The following remain accessible through source editing but have no ordinary working controls in this task:

- `appearance.theme_source` and `appearance.theme`, which lack app-theme consumers.
- `terminal.profile.per_pane.enabled`, which currently gates an unknown-profile diagnostic rather than providing named profiles.
- `session.restore_terminal_scrollback` and `session.restore_composer_draft`.
- `storage.composer_sent_limit` and `storage.recent_locations_limit`.
- All `notifications` keys.

Do not label these as restart-required working features. Their missing consumers remain outside this task. Terminal themes remain Ghostty-owned; there is no color-scheme picker, theme gallery, or new theme synchronization work here.

## Live appearance

Add the narrow shared effective appearance state required by ADR 11 for opacity and glass. Native window/chrome rendering observes it across existing and newly opened workspace windows and Settings. Reuse the existing window appearance and glass mechanisms. Do not apply transparency independently inside terminal cells or change the terminal config sandwich's zero-opacity/zero-blur overrides.

The loaded TOML value wins over the old hardcoded appearance value. When absent, use `IbudoConfig.defaults`, including opacity `0.5`. Do not migrate or rewrite user config to preserve the incidental `0.35` constant. This visible default change must be included in runtime verification.

An opacity drag is a transient preview. On release, validate and save the final value, then publish the reload result. If saving fails or the interaction is cancelled, restore the last successfully applied appearance and show the error. Discrete glass changes use the same failure behavior. Keyboard slider changes commit after the native interaction completes. Do not write a file or emit an Activity event for every drag update.

Preserve any platform-required effective fallback, such as an opaque window state, without rewriting the user's requested setting. Keep configured and effective values distinct when a fallback applies. Dynamic Ghostty-derived theme colors remain outside this task.

## Editing and source preservation

Settings holds transient field drafts; Storage owns source reading, mutation, validation, and writing. Views must not parse TOML, access files directly, or serialize the entire effective `IbudoConfig` as a replacement document.

Toggles and enum controls commit on selection. Text and numeric fields commit on Return or focus loss after validation. There is no whole-window Apply button. Invalid drafts show a field error and retain the last valid active value. Escape restores the saved field value. Category changes must not silently treat a failed draft as saved; closing the window may discard an unsaved draft without changing disk.

For a committed edit:

1. Read the current source and its revision through Storage. Keep the revision associated with the draft or preview.
2. Reject invalid source or a changed source revision with actionable feedback. Preserve the user's draft and offer explicit reload/retry; never overwrite an intervening external edit silently.
3. Change only the requested assignment, or insert the missing assignment and required section. Preserve unrelated source text, comments, unknown keys, ordering, and line endings. Preserve inline comments when replacing a value.
4. Validate the candidate with the existing loader before replacing the file. Preserve absent keys unless the user explicitly edits them.
5. Perform a safe atomic replacement with a final revision check. Serialize app-owned writes. Preserve an existing symlink and write its target; respect filesystem permissions and report read-only or broken-link failures without replacing the link or changing permissions.
6. Reload through `ConfigurationBootstrapper.reload(previousValid:)`, then apply the supported live changes and update diagnostics.

The source editor supports the syntax already accepted for the selected known keys. Do not build a general TOML formatter or silently normalize ambiguous input. If the editor cannot identify the intended assignment safely, refuse that edit and offer Open Config. Duplicate assignments must not leave a hidden older override after removal; reject ambiguous edits rather than guessing.

Removing a terminal override removes its explicit presence. It must not write the built-in value, even when the current effective value equals that default. Explain that the resulting terminal value follows Ghostty and then Ibudo fallback defaults. Do not present the loader's fallback font as a measured Ghostty font.

Malformed existing files are never repaired, truncated, renamed, or replaced by a settings interaction. When reload is using fallback state, identify it in the UI and direct the user to the source and diagnostics. Editing valid config remains possible when only the independent keymap source is invalid.

Missing files retain the established loader semantics: explicit reload can return defaults without recreating the source. An Open action does not overwrite or silently repair a missing source. Offer an explicit Create Default File action for the selected source using the existing missing-file template behavior, with create-only protection if another writer creates it first.

## Reload and state ownership

Use one app-owned configuration owner for the latest successful config/keymap values, source presence, paths, load states, and latest diagnostics. Startup seeds it. Settings and explicit reload operations use it. It is an in-memory view of file-backed state, not another persisted source of truth.

Integrate the existing terminal reload provider with that owner so Settings and `terminal.reload_config` do not maintain competing last-valid snapshots. Keep original startup/applied snapshots only where needed to explain restart-bound consumers.

After a Settings save or Reload Files:

- Publish the loader result and independent config/keymap diagnostics.
- Apply accepted opacity/glass changes to the shared appearance state.
- For accepted terminal-related TOML changes, invoke the existing `TerminalConfigReloadCoordinator`. New local terminals must also use the latest accepted configuration. An unrelated GUI edit must not reload terminal handles.
- Keep restart-bound consumers active with their original settings and show pending-restart feedback.
- Do not rebuild the live shortcut map. JSONC reload validates and exposes diagnostics; changed bindings and leader configuration take effect after restart in this task.

Invalid TOML preserves the prior valid config and source presence. Invalid JSONC independently preserves the prior valid keymap. Deleted sources continue to use the loader's existing defaults behavior. Do not collapse partial success into a single success message.

If writing succeeds but reload or runtime application fails, report Saved, not applied with the relevant diagnostic. Preserve working runtime state. Do not roll back the file automatically or imply that restarting will repair invalid source. Existing terminal reload outcomes must distinguish applied, unchanged, skipped, and failed handles without recreating shells or changing pane identities.

Calling the completed terminal reload mechanism is integration with `terminal.03`. This task adds no new Ghostty refresh mechanism, filesystem watcher, or automatic response to external file changes. Opening Settings alone does not trigger terminal reload. A visible Reload Files action lets users explicitly load external TOML/JSONC edits; Ghostty-only refresh remains the existing `terminal.reload_config` action.

## Files and diagnostics

Show the resolved `config.toml` and `keymap.jsonc` paths, with selectable/copyable text and Open Config / Open Keymap actions. Open the user-authored files in an external text editor through native file-opening behavior. Never open generated terminal sandwich files as editable settings. If no appropriate editor is available or opening fails, show a useful error and retain the visible path for recovery.

Files & Diagnostics shows the current config and keymap load states plus bootstrap or latest reload diagnostics. Include domain, severity, location when known, summary, and recovery action. Explain when defaults or the previous valid state are in use. Keep source errors separate from write failures, restart notices, and terminal application errors. A clean later reload replaces resolved current errors; historical events remain in Activity.

Use the existing Activity event store and diagnostics conventions for meaningful save/reload failures and explicit recovery. No parallel event store or general diagnostics console is added. Runtime traces use outcome codes, setting identifiers, and counts, not config contents or values. Full source paths belong in the requested local Settings UI, not public logs or general diagnostic exports.

## Verification and acceptance evidence

Pure editing tests belong under `SwiftPMTests/IbudoConfigurationSwiftPMTests/`. Cover changed/missing keys, preserved comments and unknown content, escaping, existing supported syntax, source revision conflicts, malformed source, atomic-write failures, symlinks, and explicit terminal-override removal. Extend existing loader fallback tests only where the new save/reload flow adds behavior.

Component tests verify shared configuration ownership, validation feedback, independent config/keymap failure, pending-restart state, appearance preview commit/cancel/failure, and routing to the existing terminal coordinator. Include multiple workspace stores and new terminal creation so a private stale snapshot cannot pass the tests. Terminal reload must preserve handles and pane identity.

Hosted/UI checks verify settings entry through app menu, default shortcut, and palette; singleton panel reuse; floating above workspace windows and hiding on app deactivation; no-workspace access; sidebar/search behavior; resizing; native editing/IME ownership; close/focus behavior; source opening; missing/read-only/invalid files; and understandable save/reload errors.

The implementer owns runtime verification in an isolated `IbudoDebug` instance with fixture config files. Do not operate the user's active Ibudo instance or edit their real config for testing. Capture appearance before, during, and after changes across multiple windows, persistence after relaunch, the `0.5` default, and failed-save rollback. Verify supported local terminal changes against actual running terminals and verify restart-required controls after relaunch. User feedback on readability and interaction quality is an acceptance signal; unresolved UX reports remain unresolved.

Use the repository's SwiftPM/component/hosted test split, shared DerivedData, serial Xcode recipes, and `-enableCodeCoverage NO`. Any implementation changing Swift must also pass repository-wide `swiftlint lint --no-cache --only-rule file_length`. Record actual checks and limitations in completion evidence; this specification does not claim runtime verification.

| Catalog exit criterion | Required evidence |
| --- | --- |
| Settings opens from app chrome. | Native app-menu entry, existing action routing, window reuse, and live UI evidence. |
| Supported TOML settings can be inspected and edited with one source of truth. | Inventory controls, preserved-source tests, reload-driven state, and persisted edits after relaunch. |
| Config/keymap paths are visible and editable sources can be opened. | Both resolved paths and verified external editor opening, including failure feedback. |
| Bootstrap/reload diagnostics are visible. | Invalid TOML and JSONC fixtures, fallback labels, and recovery after valid reload. |
| Valid edits apply through the existing reload path. | Shared loader integration, live appearance, existing terminal reload, and honest restart timing for startup-bound settings. |

## Explicit non-goals and remaining risks

No rich keybinding editor, shortcut recording, shortcut conflict UI, action-binding list, shortcut hint redesign, live shortcut-map replacement, file watchers, new terminal refresh backend, named terminal profiles, dynamic theme system, notification implementation, restore-feature expansion, or general configuration-framework rewrite.

No speculative caches, background polling, or performance architecture. Revision checks, atomic writes, serialized saves, and bounded diagnostic presentation protect specific data-loss and state-consistency boundaries.

No material product question remains after the user's opacity/glass decision. Implementation still needs to verify native appearance propagation, the existing TOML subset's safe editing limits, and external-editor behavior. These are verification obligations, not permission to expand scope. If evidence prevents the promised behavior, report the specific limitation before changing the contract.

## External reference checks

[Apple's Settings guidance](https://developer.apple.com/design/human-interface-guidelines/settings) supports a dedicated settings window, app-menu access, and clear category selection. The sidebar comes from the user's supplied reference. [SwiftUI Settings](https://developer.apple.com/documentation/swiftui/settings) provides a native presentation option; its example persistence choices do not override Ibudo's TOML ownership.

Local Zed references provide a comparison for rereading current text, targeted edits, atomic writes, symlink handling, and preserving unknown content: `/Users/asyl/Documents/zed/crates/settings/src/settings_store.rs`, inspected at lines 568-610, 850-925, and 2190-2221. Its JSON editing architecture is not adopted. Only Zed was available among the suggested local reference repositories during this investigation.
