# Terminal Config Reload Scope

Date: 2026-06-17

## Question

Should `Reload terminal config` apply to every existing terminal surface, or only to a narrower scope such as the focused pane?

## Current Recommendation

For the first hot-reload implementation, apply the action to all existing terminal surfaces in place.

Each live Ghostty controller should force-reparse its own effective Ibudo sandwich, preserve its running shell/session/scrollback/pane identity/focus state where applicable, and keep pane-specific Ibudo overrides intact.

This matches the likely user expectation for a global config source such as `~/.config/ghostty/config`: changing a theme, font, background, or other shared setting and choosing reload should not leave sibling panes stale.

## Deferred Tailoring

This may need to be narrowed later once we have real usage evidence.

Possible future scopes:

- focused terminal surface only
- all surfaces in the focused workspace/window
- all surfaces backed by the same user Ghostty config path
- all surfaces, with per-surface reporting when a setting cannot hot-reload

A narrower command should be named explicitly, for example `Reload Focused Terminal Config`, instead of changing the semantics of the existing global action silently.

## Product Boundary

`Reload terminal config` should remain non-destructive. It should not recreate terminals or kill running shell sessions.

If some Ghostty settings only apply at launch, that belongs in separate behavior such as a future `Restart terminal with latest config` command, with destructive behavior made explicit.

## Decision Trigger

Revisit this after the first forced hot-reload implementation ships and we can observe whether users expect global reload, focused reload, or workspace-scoped reload.
