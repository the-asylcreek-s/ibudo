# Composer And Bottom Drawer Architecture

Decision:

- The composer is a bottom drawer scoped to the workspace tab.
- Each workspace tab has one composer draft.
- Composer drafts are session-only.
- Composer history is session-only.
- The composer supports compact and expanded drawer states.
- The last drawer size/state is preserved per workspace tab.
- Closing or hiding the composer preserves the draft.
- Closing the workspace tab/window can confirm if an unsent draft would be discarded.
- The composer stays open after a successful send.
- Browser panes are not composer targets initially.

Targeting:

- The composer targets the most recent valid terminal-like pane in the current workspace tab.
- Valid initial targets are terminal panes and SSH panes.
- Opening the composer snapshots the previously focused valid terminal/SSH target.
- While the composer is open, focusing another terminal/SSH pane retargets the composer.
- Focusing browser, file tree, Git, snippets, settings, or other non-terminal surfaces does not retarget the composer.
- If the target pane closes, show `Target unavailable` and disable Send until a valid target is selected.
- If no valid target exists when the composer opens, show `No terminal target`, disable Send, and offer actions such as New Terminal Pane or Choose Target.
- The target display is clickable and opens a picker of valid terminal/SSH targets in the current workspace tab only.

Pane identity:

- Internal stable IDs remain hidden.
- User-facing tab and pane indexes are shown subtly as metadata, not as primary names.
- Pane and tab titles can be updated by the program running inside the pane where supported.
- User title overrides take priority over program-set titles.

Title priority:

| Source | Priority |
| --- | --- |
| User override title | Highest |
| Program-set title | Next |
| Shell/cwd-derived title | Fallback |
| Pane type fallback | Last |

Output format:

- The composer emits exactly one structured text format.
- The text body is preserved exactly when sending.
- Whitespace trimming is used only to determine whether the message is empty.
- Image attachments become an `Images:` section containing file paths.
- Comment chips become a `Comments:` section containing file paths, line numbers, and comment text.
- Sections only appear when present.
- Attached images are represented as paths only.
- Comment chips are created only from file/diff selections.
- Preview is opened on demand.

Example output:

```text
Refactor this function to make the branching clearer.

Images:
- /Users/asyl/Desktop/screenshot.png

Comments:
- /Users/asyl/Documents/app/src/main.ts:42: this branch is hard to follow
```

Sending:

- Send pastes immediately.
- No confirmation is required for terminal/SSH targets.
- No automatic final newline is added.
- `Enter` sends.
- `Shift+Enter` inserts a newline.
- `Option+Enter` inserts a newline.
- `Esc` closes transient overlays first, then hides the composer and preserves the draft.
- Empty sends are disabled.
- Text-only messages use normal paste.
- Messages with image paths or comments use bracketed paste when the target supports it.
- Messages with image paths or comments fall back to normal paste when bracketed paste is unavailable.

Copy output:

- Copy Output copies the exact same text that Send would paste.
- Copied output is not added to composer history.

History:

- Keep the last 50 sent messages per workspace tab.
- Only sent output is added to history.
- Recall restores the exact sent text as plain body text.
- Recall does not reconstruct image attachment UI.
- Recall does not reconstruct comment chips.

After successful send:

- Clear the active draft.
- Clear image attachments.
- Clear comment chips.
- Add the final sent text to session history.
- Keep the composer open.

Command palette actions:

- Open Composer.
- Hide Composer.
- Expand Composer.
- Compact Composer.
- Send Composer.
- Copy Composer Output.
- Open Composer Preview.
- Choose Composer Target.
- Recall Composer History.
- Clear Composer Draft.

Reference lessons:

- The composer must distinguish UI focus from delivery target.
- The delivery target should be the last valid non-composer terminal-like focus target.
- Stable internal IDs are required for targeting, persistence, command-palette actions, and clear errors.
- Human-facing indexes make pane targeting usable without exposing internal IDs.
