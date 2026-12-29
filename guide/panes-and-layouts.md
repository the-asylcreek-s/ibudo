# Panes & Layouts

Every workspace tab in ibùdó holds a split layout made of **slots**, and each slot holds one or more **panes**.

## Tabs, splits, and slots

- **Workspace tabs** (`⌘T`) each have their own split layout, Composer draft, and sidebar state. Switch tabs with `⌘1`–`⌘9` (`⌘0` jumps to the last tab), or cycle with `⌃Tab` and `⌃⇧Tab`.
- **Splits** (`⌘D` right, `⌘⇧D` down) divide the tab into side-by-side or stacked slots.
- **Slots** hold a stack of panes shown as tabs in the pane header. Press **`⌘⇧T`** to open a new terminal pane inside the *current* slot without changing your split layout, and switch between panes in that slot with **`⌃1`–`⌃9`**.

### Navigating and arranging panes

| Keybinding | Action |
| --- | --- |
| `⌘⇧T` | New terminal pane in the current slot |
| `⌘D` / `⌘⇧D` | Split pane right / split pane down |
| `⌘⌥←/→/↑/↓` | Move focus to an adjacent slot |
| `⌃⌥←/→/↑/↓` | Move the active pane into an adjacent slot |
| `⌃⌘←/→/↑/↓` | Resize: move the active pane's border |
| `⌃⌘=` | Make panes the same size |
| `⌃1`–`⌃9` | Switch to pane 1–9 in the current slot |
| `⌘⌥↩` | Maximize or restore the focused pane |
| `⌘W` | Close the active pane |

You can also **drag a pane tab** to reorder panes inside a slot, move a pane into another slot, or drop it onto an edge to create a new split.

- **Resizing:** drag a border, or press `⌃⌘` and an arrow to move it. The border moves the way the arrow points: the one to the pane's right or below it, or, if there is none, the one to its left or above it. Hold the key to keep going. Each press moves it 30 points; change that in **Settings → Terminal → Resize panes by**, or press `⌘K` on a **Resize Pane** row in the Command Palette to pick another distance once. **Make Panes the Same Size** (`⌃⌘=`) gives panes side by side the same width and stacked panes the same height.
- **Renaming:** rename any pane (or clear a custom title) from the Command Palette (`⌘K`) or pane tab menu. Untitled terminals automatically show their current folder name and clear program titles on exit.
- **Closing:** closing the last pane in a tab closes the tab. Behavior when a workspace's final terminal exits is configurable in **Settings → Terminal → When the last pane exits**.
- **Placement & appearance:** in Settings you can choose where new panes and tabs appear (`new_pane_position`, `new_tab_position`), adjust **Dim unfocused splits**, and switch pane header tabs between **Classic** (underline) and **Glass**.

## Floating pane

A floating pane is a terminal in front of the window, for a quick job. Run **New Floating Pane** from `⌘K`, or set `open_in = "floating"` on a [program](#programs). Only one can be open, and the window behind it takes no clicks or keybindings. `⌘W`, its close button or `exit` ends it.

**Dock** in its header moves it to a new pane, a split or a new tab. The program keeps running. A docked pane cannot float again. The keys that open a pane dock it in the same place: `⌘⇧T` for a new pane, `⌘D` and `⌘⇧D` for a split, `⌘T` for a new tab. You can also give each **Dock Floating Pane** action its own key in **Settings → Keybindings**.

The window behind it blurs. Change that and the pane's shadow in **Settings → Appearance → Panes**.

## Popup

A popup is a small window that stays above all apps and spaces. Right-click a terminal pane's header and pick **Open in Popup**, or run it from `⌘K` for the focused pane. You can type in it without bringing ibùdó forward. `⌃⌘M` minimises it to a small row with its name and status, and reopens it. `⌘W`, its close button or **Put Back** in the pane's old slot returns the pane. Nothing restarts either way.

You can open several. `⌃⌘M` and **Put Back** in `⌘K` act on the one you used last.

Only terminals, local or SSH, can float or go in a popup.

---

## Programs

A program is a named command you open often, such as Lazygit, Codex or a dev server. Add one in **Settings → Programs**, or in `~/.config/ibudo/config.toml`:

```toml
[terminal.programs.lazygit]
name = "Lazygit"            # required
command = "lazygit"         # required, one line
folder = "~/Documents/site" # optional, a full path or ~/...; without it, the focused pane's folder
open_in = "split_right"     # optional: pane (default), split_right, split_down, tab or floating
close_on_quit = true        # optional, true by default
```

Type its name in the Command Palette (`⌘K`) and press `↩`, or press `<leader> f x` to list only your programs. Press `⌘K` on its row to open it somewhere else this once. To give it a keybinding, open the program in **Settings → Programs** and set **Keys**. Removing a program removes its keys. You can also add `program.open` to `keymap.jsonc` yourself, which lets a keybinding name a `place` to open it in:

```jsonc
"<leader> r g": ["program.open", { "program": "lazygit" }],
"<leader> r t": ["program.open", { "program": "lazygit", "place": "tab" }]
```

ibùdó opens a shell and types the command at its prompt. If you type first, the command is not sent. When the command succeeds, its pane closes unless `close_on_quit` is off. When it ends with an error, which most commands do if you stop them with `⌃C`, the shell stays so you can read what happened. The command is never run again on its own: a restored pane, or one reopened after the terminal server restarts, is a plain shell.

Closing the pane needs `shell_integration`, which is on by default, and `zsh`, `fish` or `bash` 4.4 or later. In any other shell, such as macOS's own `bash`, the command can take up to 10 seconds to appear and the pane stays open.

From an SSH pane, a program without a `folder` opens on that host, in the folder you are in there. This needs `zsh`, `fish` or `bash` 4.4 or later as the shell there. With any other shell you get an ordinary SSH pane and the command is not typed. A program with a `folder` always opens on your Mac.

In another Mac's workspace you see that Mac's programs, and you edit them on that Mac. If none show, update ibùdó there.

---

## Pane types

### Terminal panes

Powered by `libghostty` and backed by ibùdó's background terminal server (`IbudoServer`), so running shells survive app restarts.

- **Working directory inheritance:** new terminal panes and tabs inherit the working directory of the focused local terminal pane. When opened from an SSH pane, they open a local terminal on the workspace's Mac (falling back to the tab's first terminal directory, or your home folder).
- **Shell integration:** tracks your working directory and prompt state automatically in `zsh`, `bash`, and `fish`.
- **Clickable links (`⌘`-click):** `⌘`-click a web URL to open it in your configured destination (**Settings → General → Open terminal links in**), a file path (including `file:line`) to open a File Preview at that line, or a folder path to reveal it in the Files sidebar.
- **Ghostty config:** optionally inherit terminal styling from your Ghostty config (**Settings → Terminal → Read Ghostty user config**).

### Managed SSH panes

Full terminal panes connected through saved SSH profiles with remote directory tracking, file browsing/search, drag-and-drop uploads, and port forwarding. See [Remote Macs & SSH](remote-and-ssh.md).

### Browser panes

An embedded WebKit browser pane for local dev servers, docs, and PR previews.

- Open one via `⌘K` (**New Browser Pane in Current Slot**), the menu bar, or by `⌘`-clicking a terminal link when **Settings → General → Open terminal links in** is set to ibùdó's browser.
- Keybindings while focused: `⌘L` focus address bar, `⌘[` back, `⌘]` forward, `⌘R` reload. You can also copy the URL or open the page in your default browser from `⌘K`.
- **SSH port forwarding:** opening a `localhost` URL into a Browser pane from an SSH pane binds the pane to that host (shown with a host badge) and forwards extra `localhost` ports the page requests.
- Search provider and pull request destination are configurable in **Settings → General → Links**.

### File Preview panes

Read-only views opened from `⌘P`, the Files sidebar, or `⌘K` (**Open Local File Preview**).

- Supports syntax-highlighted text with line numbers, source or rendered Markdown (**Settings → Files & Git → Open Markdown as**), optional line wrapping, images (PNG, JPEG, GIF, HEIC, TIFF, BMP — including animated GIFs and APNGs that update live), and Quick Look previews for PDFs, videos, and Office/iWork documents.
- Select lines in a text preview to add a line-referenced comment chip to the Composer.
- From the preview or `⌘K`, you can copy the path or selection, reveal the file in Finder, open it in an external editor, or download it when previewing from a remote host.

### Diff panes

An expanded Git diff view opened from the Git sidebar. Unlike the Git sidebar, a Diff pane stays pinned to the repository it was opened from even when you focus a terminal in another directory.

- Toggle the changed-files rail, mark files as viewed, and jump between changed files and hunks.
- Stage or unstage whole files or individual hunks, and revert changes (with confirmation).
- Changed images — including animated GIFs, PNGs, and WebPs — preview inline across uncommitted, commit, branch, and stash diffs.
- Select diff lines to create line-referenced comment chips in the Composer.
