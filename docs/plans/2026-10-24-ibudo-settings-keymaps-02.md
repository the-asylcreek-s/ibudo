# Settings surface implementation plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Implement the approved native floating Settings panel with safe file-backed edits and live opacity/glass.

**Architecture:** Storage owns typed setting metadata and targeted source edits. App composition owns configuration reload and application; AppShell owns native presentation and appearance. Existing startup-bound services retain their settings until restart.

**Tech stack:** Swift, SwiftUI/AppKit, existing TOML loader, SwiftPM and Xcode tests.

**Source spec:** [Settings surface and config editing](../specs/2026-10-24-ibudo-settings-keymaps-02-design.md)

## 1. Safe configuration edits

Own `IbudoStorage/Configuration/` additions and configuration SwiftPM tests. Add a small typed inventory for the supported fields and a source editor that preserves unrelated bytes, comments, absent overrides, and symlinks. Validate through `IbudoConfigLoader`, reject malformed/ambiguous input and stale revisions, write atomically, and create selected missing templates only on explicit request. Keep filesystem work out of UI. Verify focused configuration SwiftPM tests, including refusal paths and inheritance. Stop and reconcile the contract if accepted syntax cannot be safely edited without rewriting unrelated source.

## 2. Runtime ownership and native UI

Own new Settings UI/controller files, app composition, shell action/menu integration, and appearance observation. Reconcile current initialization and focus routing first. Share the latest loader result with explicit terminal reload and new terminals. Preserve startup snapshots for restart labels. Implement the spec's six categories, search, drafts, validation, source actions, and diagnostics. Add a singleton native window using existing AppKit/SwiftUI conventions. Apply opacity/glass across current and new windows, with preview rollback on failure. Reuse existing terminal reload and activity recording; do not add watchers or live shortcut-map rebuilding.

Add focused component tests for shared state, restart indicators, independent failure, appearance lifecycle, command availability, and terminal reload integration. Update `project.yml` membership if needed and regenerate the Xcode project. Verify the Debug build and focused serial component checks before UI acceptance.

## 3. Review and live acceptance

Obtain spec-compliance and quality reviews and resolve blocking findings. Use an isolated IbudoDebug configuration/storage root for live tests, never the user's production config. Verify entry points, no-workspace access, singleton reuse, native typing, search/navigation, source opening, save/reload failures, restart persistence, local terminal changes, and opacity/glass across windows. Capture screenshots and relevant evidence under a stable project/artifact location.

Run affected SwiftPM/component tests, Debug build, repository-wide `swiftlint lint --no-cache --only-rule file_length`, and diff checks. Xcode uses the shared DerivedData from `justfile`, serial tests, and `-enableCodeCoverage NO`. Record results and material limitations in a completion document; update the related tracker only after the exit criteria are met.

## Constraints

Work on `main`, as requested. Do not commit. Keep source files within file-length limits without suppressions or unrelated test edits. No new theme system, keybinding editor, watchers, service reconstruction, or unsupported setting consumers. Preserve any concurrent user edits. Replan only if actual source or runtime evidence prevents the approved behavior.
