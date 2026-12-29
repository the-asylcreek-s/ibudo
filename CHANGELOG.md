# Changelog

## 0.9.0

- **Themed Settings window:** Settings now matches the app's chrome and active theme, with Notifications, Links, and Storage grouped under General.

## 0.8.0

### Features
- **Floating pane:** open terminals or programs in an overlay over your workspace, dock them into tabs, and tune blur in Settings.
- **Popup windows:** pop panes into their own windows from the header menu or a key, and minimise them to one row.
- **Move panes between tabs:** move an open pane into another tab without losing its running session.
- **Offline workspace card:** when a connected Mac goes offline, panes dim behind a single reconnect card instead of repeating banners on every pane.

### Fixes
- **SSH file comments:** commenting on an SSH file now works even when the SSH pane lives in another tab.
- **Leader key panel:** blurs the content behind the panel for clearer readability.

## 0.7.0

### Features
- **Programs:** define named commands and keybindings in Settings, and launch them in new panes from the Command Palette or a key.
- **Keybindings editor:** search, record, change, and reset keybindings directly on the Keybindings page in Settings without losing `keymap.jsonc` edits.
- **Find open panes:** search and jump to open panes across every connected Mac from the Command Palette.
- **More keyboard actions:** resize or equalize panes, jump to panes needing attention, reconnect SSH, and manage tabs from keys or the palette.

### Fixes
- **Panel and leader keys:** panel keybindings run only while focus is in the sidebar, and leader keys work from text fields and the composer.
- **Offline feedback:** the offline notice stays on top of every pane, and queued Git or panel actions report dropped-link failures.

## 0.6.0

### Features
- **Copy files anywhere:** copy selected files and folders between this Mac, other Macs, and SSH hosts, with folder creation in the picker.
- **Bell notifications:** view Git actions, server notices, copy confirmations, and pane alerts in the bell while ibùdó is in front.
- **Stay on screen:** terminals, Files, Git, search, and previews stay visible through SSH drops, offline spells, and Mac switches.
- **SSH reconnect folder:** reconnecting an SSH pane returns to the folder it was in before the drop.
- **Skipped update notes:** the update window now shows release notes for every version between your build and the latest release.

### Fixes
- **GitHub pull requests:** handle renamed repositories, forks, SSH aliases, single-branch clones, and merges after harmless detail changes.
- **Maximized pane focus:** keyboard focus stays with the maximized pane.

## 0.5.0

### Features
- **Custom noise filters:** choose which files and folders to hide in Settings or config. Changes apply immediately across Files, search, and SSH.
- **Settings layout:** clearer hierarchy across sections, boxed font previews, per-setting undo buttons, and the active theme shown above the theme scopes.

### Fixes
- **Terminal tabs:** untitled terminals show their folder name, program titles clear on exit, and closing the last pane closes the tab.
- **Theme picker:** opens on the current theme, and picking another theme while one is downloading keeps your latest choice.
- **Server notice:** stays in the terminal corner instead of covering an open sidebar.

## 0.4.0

- **Faster startup:** warm launches open straight into your workspace without flashing a blank screen, and server update notices appear in the background.
- **SSH file search:** you can now search folders on SSH hosts directly from the Files panel.
- **Cleaner splits:** pane headers are tidier, and unfocused splits dim so the active pane stands out.
- **New Settings defaults:** set the default sidebar width, where terminal links open, Files preview and visibility options, and Git author photos.
- **Updated shortcuts:** `⌘K` now opens the Command Palette and `⌘P` opens file search.
- **Clearer error messages:** Git, GitHub, SSH, Files, and upload errors now say what went wrong instead of failing silently, and browser panes support longer URLs.

## 0.3.0

- **SSH ports and browser forwarding:** the Ports panel now lists listening ports on SSH hosts so you can open them directly. Browser tabs opened from an SSH host show the host's badge, stay tied to that host, and forward extra localhost ports the page calls.
- **fish and Bash shell support:** added prompt and resize support for `fish` (including fish 3), folder and prompt tracking for local Bash panes, and preserved Bash command timers and nested prompts over SSH.
- **Animated image previews in diffs:** changed images now preview in Commit, Branch, and Stash diffs instead of showing as binary files, and animated GIFs, PNGs, and WebPs play in diffs and File Preview while updating live.
- **Reveal folder links:** clicking a folder link in a terminal reveals that folder in the Files panel.
- **Git worktrees and reliability:** you can open a terminal in a branch's worktree, PR checkouts name any blocking worktree instead of failing unclearly, running Git commands finish even if you disconnect or switch away, and symlinked or same-named repositories work cleanly.
- **Remote paste and file transfers:** dropping files onto remote panes now uploads them, failed pastes explain why (including size limits or files copied on another Mac), old paste folders clean themselves up, and parallel copies hold up better on slow links.
- **SSH sessions:** SSH panes now show the host's login message, fall back to a UTF-8 locale when the host sets none, and close automatically if left at an authentication prompt for two minutes.
- **Notifications and multi-Mac panels:** banners now appear for panes out of sight, finished panes stay unread while the window is closed, and the Files and Git panels keep their state when switching between Macs.

## 0.2.2

- **New About window:** the name draws itself when the window opens. Click it to watch again, or click the versions to copy them for a bug report.
- **Release notes:** the update window and the release page now say what changed.
- **Licences:** the app and the server now include the licence of every open source library they use.
