# Settings surface implementation evidence

Date: 2026-10-24
Task: `settings-keymaps.02`
Status: Complete

## Delivered behavior

One app-owned floating Settings panel exposes the 15 supported TOML fields, fixed-inventory search, source-file actions, and current configuration diagnostics. It uses the existing `settings.open` action and Command-Comma binding. The files remain authoritative; GUI writes preserve comments, unrelated keys, absent terminal overrides, symlinks, and file metadata. Stale source revisions and unsafe edits are rejected.

Opacity and glass update the shared window appearance. Terminal settings use the existing local reload coordinator, and new terminals read the latest accepted configuration. Startup-bound consumers keep their active values until restart, with pending-restart feedback. Failed terminal application remains retryable through Reload Files.

The user's subsequent visual feedback is implemented with a native full-height sidebar and detail-aligned unified toolbar, using public AppKit APIs inside the floating panel. Native search, source-list selection, category icons, and real Back/Forward history replace the custom split/header. The design document records that refinement and its Apple references.

## Automated verification

- Configuration SwiftPM suites: 66 tests passed, including source preservation, symlink handling, metadata preservation, revision conflicts, ambiguous TOML refusal, and override removal. Independently rerun by the storage quality reviewer.
- Focused component suites: 62 tests passed across `SettingsConfigurationTests`, `SettingsAppearanceTests`, `TerminalConfigReloadCoordinatorTests`, and `TerminalRuntimeBootstrapTests` before the native chrome refinement.
- Focused appearance unit checks passed: `IbudoThemeTests`, `WindowGlassBackgroundTests`, and `WindowAppearancePlanTests`.
- Debug build passed before the native chrome refinement.
- Repository-wide `swiftlint lint --no-cache --only-rule file_length` passed with warning-level findings and no errors before the native chrome refinement.
- Storage and application spec/quality reviews found no remaining shipping blockers before the chrome refinement. Earlier findings around TOML ancestors, file metadata, pending terminal retry, and removal retry intent were fixed and covered.
- Final native chrome refinement: Debug build and 15 focused configuration/appearance tests passed, including navigation history and AppKit split/toolbar structure. Quality re-review found no blockers.
- Final repository-wide file-length lint passed with 66 warnings and zero errors. Final `git diff --check` passed.

## Observed IbudoDebug behavior

Live testing uses `IBUDO_DEBUG_SETTINGS_ROOT` pointing to `/Users/asyl/.codex/artifacts/ibudo/settings-keymaps-02-2026-10-24`. The Debug-only override isolates configuration, SQLite storage, and runtime traces. The user's production Ibudo and configuration are not used.

- Command-Comma opens Settings, repeated use reuses its category, and Command-W from a text field closes the panel while preserving the terminal.
- Search for `font` shows matching controls; selecting Font size clears search and reveals Terminal settings.
- Changing opacity from the default 50% to 72% persists. Selecting glass Off updates the visible window appearance. TOML comments and an unknown `[future]` table remain intact.
- Changing terminal font size to 18 applies through the existing reload path. The UI reports one applied terminal, and runtime traces retain the same pane identity.
- Invalid font size `-5` shows validation feedback; Escape restores 18 without saving the invalid value.
- Use Ghostty/default removes `font_size` from disk and displays inherited/default status.
- An external edit made during a font-size draft causes a revision-conflict refusal. Reload source and retry draft saves 16 and preserves the external comment.
- Invalid TOML produces visible source diagnostics. Restoring valid TOML and Reload Files clears them.
- Open Config opens the exact isolated `config.toml` in Zed. This machine has no working default JSONC editor association; Open Keymap reports the actionable native-open failure and leaves its selectable path visible.
- The final panel's sidebar extends behind the traffic lights. Native Back/Forward controls and title align with the detail column, and native selection uses the system accent color with readable white text/icons.
- Native Back navigation, search undo, repeated close/reopen, and opening Settings from the command palette work. The panel retains its size on reopen. After relaunch, the saved opacity, glass, and font values remain loaded.
- A read-only TOML fixture rejects an opacity save and leaves the saved value unchanged; restoring permissions and retrying succeeds. Component coverage verifies effective-appearance rollback.
- Invalid JSONC shows a keymap error while config remains loaded. Restoring the keymap and pressing the native Reload Files toolbar action clears the diagnostic.

Logs, fixture files, and `settings-native-interface.png` are kept under the artifact directory above. Xcode uses the repository's shared DerivedData, serial testing, and disabled code coverage.

## Scope limits

Existing SSH sessions, shortcut maps, and startup-bound services retain the documented restart requirements. No rich keybinding editor, watcher, dynamic theme system, or new terminal refresh backend was added. The full application test suite, non-Latin IME composition, and direct app-menu activation with all workspace windows hidden are not claimed as verified by this task's focused checks. Native menu wiring is implemented; live entry checks used Command-Comma and the command palette. The existing main-window close policy orders its window out rather than destroying it, and the UI automation reactivates that window when inspecting the app.

## Native form and titlebar follow-up

The user's final visual feedback replaced per-setting cards with native `Form(.grouped)` sections. Labels and concise help lead each row; fields, switches, pickers, and sliders align on the trailing side. Validation, retry, override removal, source access, and restart feedback remain available.

Back/Forward now use one momentary `NSToolbarItemGroup`. Live clicks navigate in both directions, and the native control draws the internal vertical divider. The panel no longer suppresses its titlebar background. The form retains its default scroll background and scroll-edge treatment: Apple's [macOS 15 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-15-release-notes) document that hiding a form's scroll background opts out of seamless titlebar scrolling.

Live IbudoDebug verification confirmed blurred content underneath the titlebar, compact native form sections, readable controls, and retained field saves. An opacity slider accessibility regression introduced by the form conversion was caught and corrected; it again exposes its label, percentage, identifier, and native adjustable value. The fixture is isolated under the artifact directory's `native-form-fixture/` subfolder. Saved opacity and font-size edits were checked on disk; diagnostic fixture changes were restored.

Final follow-up checks: Debug build passed; 16 focused configuration/appearance tests passed; file-length lint passed with 66 warnings and zero errors; diff check passed. The regression coverage includes native segmented toolbar actions and the real hosted form's scroll viewport extending beneath the titlebar while preserving its top content inset. Quality review found no blockers. Screenshots: `settings-grouped-interface.png` and `settings-titlebar-scroll.png` in the artifact directory.

## Catalog exit criteria

| Criterion | Evidence |
| --- | --- |
| Opens from app chrome | Existing Settings action, native app-menu wiring, live shortcut and palette entry, singleton floating panel. |
| Supported TOML settings have one source of truth | Typed inventory, targeted source editor, preservation/conflict tests, live writes and relaunch persistence. |
| Source paths and opening | Resolved selectable paths, verified TOML opening in Zed, actionable JSONC association failure. |
| Load diagnostics visible | Live invalid TOML and JSONC fixtures, independent states, clean reload recovery. |
| Edits apply through existing reload | Shared configuration owner, live appearance, real local terminal reload and new-terminal coverage, restart labels. |
