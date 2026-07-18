# terminal-context.05 tmux native navigation correction

## Goal

Make directional movement inside tmux responsive while preserving tmux's native choice among eligible panes and Ibudo's no-wrap transition to adjacent Ibudo panes.

## Contract

- Neovim navigation remains unchanged.
- Movement originating inside tmux uses native `select-pane -L/-R/-U/-D` relative to the active pane in the known tmux window at execution time.
- Ibudo prevents tmux's outer-edge wrapping before selection.
- The foreground path uses one tmux process and returns whether the source was at the requested edge plus the resulting active pane ID.
- A confirmed tmux edge continues through the existing broker to an adjacent Ibudo pane.
- A successful native selection is handled without a synchronous full topology refresh.
- Full tmux context reconciliation happens asynchronously after successful movement.
- Stale or missing source identity fails safely and must not select a different pane.
- Explicit geometric edge selection when entering another Ibudo tmux-backed terminal remains unchanged.
- Tmux process completion must not incur fixed polling intervals.

## Acceptance

- In a layout with one full-width upper pane and two lower panes, moving down lets tmux choose the most recently active eligible lower pane.
- Moving at a tmux outer edge does not wrap and still falls through to Ibudo pane focus.
- The normal source-movement path issues one foreground tmux command and no synchronous topology refresh.
- Command failure and timeout remain failed tool actions.
- Existing zoomed-window and cross-Ibudo target-entry behavior remain intact.

## Non-goals

- Neovim changes.
- Tmux configuration or helper-plugin changes.
- Copy mode, resizing, swapping, pane creation, previous-pane traversal, or remote SSH behavior.
- Replacing the existing cross-Ibudo target-entry geometry contract.
