# Files Panel Stale-While-Revalidate Refresh

Status: Not implemented
Created: 2026-07-09
Source task: file-preview.04

## Problem

The Files panel can show a loading state when a previously loaded directory is
refreshed by the local file watcher. That is acceptable for `file-preview.04`,
but it makes routine auto-refresh feel more disruptive than necessary after the
initial load.

## Goal

Keep the last loaded Files panel rows visible while an already loaded directory
is being refreshed, then replace them with the refreshed listing when the
request completes.

## Scope

- Add stale-while-revalidate behavior for already loaded Files panel
  directories.
- Preserve the current initial-load loading state for directories that have not
  loaded before.
- Decide explicitly whether the behavior applies only to watcher-triggered
  refreshes or also to manual `file_tree.refresh`.
- Keep stale-result discard and root-retarget safety intact.
- Add focused model and component coverage for pending refresh, success,
  failure, retarget, and stale-result cases.

## Non-Goals

- File mutations, editing, search, Git status, or remote file trees.
- New watcher scopes or watcher lifecycle behavior.
- New persistent settings or user-facing toggles.

## Acceptance

- A watcher refresh for an already loaded directory does not blank the existing
  rows with a loading state.
- Initial directory loads still communicate loading normally.
- Failed refreshes keep or restore the previous loaded rows while surfacing the
  existing failure diagnostics.
- Retargeted or stale refresh results cannot overwrite the current Files panel
  state.
