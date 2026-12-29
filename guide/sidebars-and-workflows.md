# Sidebars, Git, Composer & Snippets

The right sidebar switches between **Files**, **Git**, **Snippets**, **Ports**, **SSH**, and **Activity**. Clicking the active sidebar button again collapses it. You can drag the sidebar edge to resize it, or set a default width in **Settings → Appearance → Sidebar width**.

**Files** and **Git** follow the working directory of whichever local terminal or managed SSH pane you focus, and **Ports** follows its host.

Opening a panel or clicking in its lists leaves the cursor in your pane. Press **`⌘⇧E`** to move it into the Files, Git, Snippets or SSH panel, and `⌘⇧E` again or **`Esc`** to go back. Keybindings that belong to a panel run only while the cursor is in it.

---

## Files

- Browse the focused terminal or SSH pane's working directory and open any file in a read-only **File Preview** pane.
- Right-click (or use `⌘K`) to copy full or relative paths, reveal in Finder, or open externally.
- **Quick search (`⌘P`):** fuzzy-find files across the current folder — works on both local directories and SSH hosts.
- **Visibility & noise filters:** toggle dotfiles and noise filtering directly in the panel, or configure defaults and custom hidden names (for example `node_modules`, `.build`) in **Settings → Files & Git**. Custom noise filters apply immediately across Files, search, and SSH.
- `⌘`-clicking a folder link inside a terminal reveals that folder in the Files panel.

---

## Git & GitHub PRs

Follows the nearest Git repository for the focused terminal or SSH pane (including worktrees and symlinked repos).

- **Changes & staging:** view changed files, inspect inline diffs, or open a dedicated **Diff pane** pinned to the repo. Stage or unstage individual files, entire folders, or specific hunks, and revert changes (with confirmation).
- **Merge conflicts:** resolve conflicted regions inline with **Use current**, **Use incoming**, or **Use both** (with undo); staging is blocked until conflict markers are cleared.
- **Commits:** write a commit message and press **`⌘↩`** with the cursor in the Git panel to commit, or amend the last commit.
- **Branches & worktrees:** create, switch, rename, fast-forward, delete local or remote branches, check out remote branches, set/unset upstreams, compare directly against a branch, and open a terminal in a branch's worktree.
- **Remote sync:** Fetch (including Fetch & Prune and Fetch All), Pull (Merge, Rebase, or Fast-Forward), Push, Publish Branch, and Copy Remote URL — all also available from `⌘K`.
- **Stashes & History:** create, apply, pop, and drop stashes; inspect stash diffs and commit history diffs (with optional GitHub author photos in **Settings → Files & Git**).
- **GitHub Pull Requests:** when `gh` is installed and authenticated, browse and filter PRs, inspect checks, reviews, and merge status, create new PRs, open a PR in an embedded Browser pane or your default browser (**Settings → Browser → Open pull requests in**), copy the PR URL, check out a PR branch, close, or merge PRs.

---

## Ports

Automatically lists listening TCP ports on the focused pane's host — your local Mac, a remote Mac workspace, or a connected SSH host.

- Each row offers **Copy URL** and **Open** (opens in your system browser).
- For ports on an SSH host, ibùdó automatically forwards the connection over a local relay URL when you copy or open it.

---

## Composer & comment chips

![Inline Git diff in the sidebar with the bottom composer open](../design/showcase/diff-and-composer.png)

Each workspace tab has a shared multiline **Composer** drawer for drafting longer prompts, shell commands, or review notes before pasting them into a terminal — useful for CLI workflows and coding agents.

- **Open / resize:** toggle the Composer from the bottom bar or `⌘K` (**Toggle Composer**), switch between compact and expanded height, and press **`Esc`** to hide it.
- **Multiline editing:** press **`⇧↩`** or **`⌥↩`** to add a new line; **`↩`** (or **`⌘↩`**) sends the draft.
- **Comment chips:** select lines in a **File Preview** pane, a **Diff** pane, or **Neovim** (`:IbudoComment`) to attach line-referenced comments to the Composer.
  - Click any chip to jump back to its source lines, or browse all comments in the current tab via **`<leader> f m`** in the Command Palette.
  - Comment chips are local to your draft — they are not persisted into the repository or posted as PR comments.
- **Send or copy:** sending pastes your draft plus a formatted `Comments:` block cleanly into the focused terminal or SSH pane without pressing Return in the terminal automatically. Press **`⌘⇧C`** inside the Composer to copy the rendered text instead.

---

## Snippets

Store reusable commands or text blocks and insert them into any terminal or SSH pane.

- Manage snippets in the **Snippets** sidebar (create, edit, copy, paste, or delete with confirmation).
- Trigger any snippet from the keyboard via **`<leader> f n`** (or `⌘K` → Snippets).

---

## Activity & SSH panels

- **Activity:** shows recent app-wide operations (Git, GitHub, file transfers, and diagnostics) so you can inspect errors and status details.
- **SSH:** lists your saved SSH profiles for one-click connections; see [Remote Macs & SSH](remote-and-ssh.md).
