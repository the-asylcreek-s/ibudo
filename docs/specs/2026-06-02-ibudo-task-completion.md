# Ibudo Task Completion Tracker

Date: 2026-06-02

This file tracks completion for tasks in `docs/specs/2026-06-02-ibudo-task-catalog.md`.

Status values:

- `Not started`: no accepted completion evidence yet.
- `In progress`: work has started, but exit criteria are not fully met.
- `Complete`: exit criteria are met and linked evidence exists.

## Layer 0: Product And Architecture Contracts

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `product-contracts.01` | Product Boundary Contract | App Shell | Complete | `docs/specs/2026-06-02-ibudo-product-boundary-contract-design.md` |
| `architecture-contracts.01` | Native Architecture Contract | App Shell | Complete | `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md` |
| `architecture-contracts.02` | Pane And Context Contract | Panes and Layout | Complete | `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md` |
| `architecture-contracts.03` | Storage And Restore Contract | Storage and Restore | Complete | `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md` |
| `architecture-contracts.04` | Git And Changes Contract | Git and Changes | Complete | `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md` |

## Layer 1: Native App Foundation

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `app-shell.01` | Buildable macOS App Skeleton | App Shell | Complete | `docs/specs/2026-06-02-ibudo-app-shell-01-design.md`; `docs/plans/2026-06-02-ibudo-app-shell-01.md`; build/test/runtime evidence from implementation notes |
| `app-shell.02` | Main Window And App Chrome | App Shell | Complete | `docs/specs/2026-06-02-ibudo-app-shell-02-design.md`; `docs/plans/2026-06-02-ibudo-app-shell-02.md`; `docs/specs/2026-06-02-ibudo-app-shell-02-completion.md`; `docs/specs/2026-06-09-single-fixed-workspace-surface-design.md`; `docs/plans/2026-06-09-single-fixed-workspace-surface.md`; `docs/specs/2026-06-09-native-titlebar-tab-chrome-design.md`; `docs/plans/2026-06-09-native-titlebar-tab-chrome.md`; `docs/specs/2026-06-09-native-titlebar-tab-chrome-completion.md` |
| `app-shell.03` | App Module Boundaries | App Shell | Complete | `docs/specs/2026-06-02-ibudo-app-shell-03-design.md`; `docs/plans/2026-06-02-ibudo-app-shell-03.md`; `docs/specs/2026-06-02-ibudo-app-shell-03-completion.md` |

## Layer 2: Identity, Actions, Storage, Diagnostics

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `storage-restore.01` | SQLite Store And Migration Runner | Storage and Restore | Complete | `docs/specs/2026-06-02-ibudo-storage-restore-01-design.md`; `docs/plans/2026-06-02-ibudo-storage-restore-01.md`; `docs/specs/2026-06-02-ibudo-storage-restore-01-completion.md` |
| `settings-keymaps.01` | Config And Keymap Loading | Settings and Keymaps | Complete | `docs/specs/2026-06-03-ibudo-settings-keymaps-01-design.md`; `docs/plans/2026-06-03-ibudo-settings-keymaps-01.md`; `docs/specs/2026-06-03-ibudo-settings-keymaps-01-completion.md` |
| `settings-keymaps.02` | Settings Surface And Config Editing | Settings and Keymaps | Complete | `docs/specs/2026-10-24-ibudo-settings-keymaps-02-design.md`; `docs/plans/2026-10-24-ibudo-settings-keymaps-02.md`; `docs/specs/2026-10-24-ibudo-settings-keymaps-02-completion.md` |
| `command-system.01` | Stable Action Registry | Command System | Complete | `docs/specs/2026-06-03-ibudo-command-system-01-design.md`; `docs/plans/2026-06-03-ibudo-command-system-01.md`; `docs/specs/2026-06-03-ibudo-command-system-01-completion.md` |
| `command-system.02` | Key Routing And Shortcut Resolution | Command System | Complete | `docs/specs/2026-06-03-ibudo-command-system-02-design.md`; `docs/plans/2026-06-03-ibudo-command-system-02.md`; `docs/specs/2026-06-03-ibudo-command-system-02-completion.md` |
| `command-system.03` | Command Palette Foundation | Command System | Complete | `docs/specs/2026-06-04-ibudo-command-system-03-design.md`; `docs/plans/2026-06-04-ibudo-command-system-03.md`; `docs/specs/2026-06-04-ibudo-command-system-03-completion.md` |
| `settings-keymaps.03` | Keybinding Editor And Shortcut Hints | Settings and Keymaps | Not started |  |
| `command-system.04` | Ibudo CLI And Control Contract | Command System | Complete | `docs/specs/2026-06-30-ibudo-command-system-04-design.md`; `docs/specs/2026-07-01-ibudo-command-system-04-completion.md` |
| `activity-diagnostics.01` | Activity Event Store | Activity and Diagnostics | Complete | `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-design.md`; `docs/plans/2026-06-05-ibudo-activity-diagnostics-01.md`; `docs/specs/2026-06-05-ibudo-activity-diagnostics-01-completion.md` |
| `activity-diagnostics.02` | Runtime Trace And Log Policy | Activity and Diagnostics | Complete | `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-design.md`; `docs/plans/2026-06-05-ibudo-activity-diagnostics-02.md`; `docs/specs/2026-06-05-ibudo-activity-diagnostics-02-completion.md` |

## Layer 3: Pane And Layout Runtime

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `panes-layout.01` | Workspace Tab Model | Panes and Layout | Complete | `docs/specs/2026-06-05-ibudo-panes-layout-01-design.md`; `docs/plans/2026-06-05-ibudo-panes-layout-01.md`; `docs/specs/2026-06-05-ibudo-panes-layout-01-completion.md` |
| `panes-layout.02` | Split Tree Runtime | Panes and Layout | Complete | `docs/specs/2026-06-06-ibudo-panes-layout-02-design.md`; `docs/plans/2026-06-06-ibudo-panes-layout-02.md`; `docs/specs/2026-06-06-ibudo-panes-layout-02-completion.md` |
| `panes-layout.03` | Pane Focus And Lifecycle | Panes and Layout | Complete | `docs/specs/2026-06-11-ibudo-panes-layout-03-design.md`; `docs/plans/2026-06-11-ibudo-panes-layout-03.md`; `docs/specs/2026-06-11-ibudo-panes-layout-03-completion.md` |
| `panes-layout.04` | Pane Operations | Panes and Layout | Complete | `docs/specs/2026-06-11-ibudo-panes-layout-04-design.md`; `docs/plans/2026-06-11-ibudo-panes-layout-04.md`; `docs/specs/2026-06-11-ibudo-panes-layout-04-completion.md`; `docs/plans/2026-06-12-ibudo-menu-shortcut-source-of-truth.md`; `docs/plans/2026-06-12-ibudo-native-menu-shortcut-routing.md`; `docs/plans/2026-06-12-native-shortcut-bridge.md`; `docs/plans/2026-06-12-native-view-menu-availability-refresh.md`; `docs/plans/2026-06-12-shared-request-aware-availability.md` |
| `workspace.01` | Workspace Runtime Model | Panes and Layout | Complete | `docs/specs/2026-06-20-ibudo-workspace-01-design.md`; `docs/plans/2026-06-20-ibudo-workspace-01.md`; `docs/specs/2026-06-20-ibudo-workspace-01-completion.md` |
| `workspace.02` | Workspace Actions And Header Switcher | App Shell | Complete | `docs/specs/2026-06-21-ibudo-workspace-02-design.md`; `docs/plans/2026-06-21-ibudo-workspace-02.md`; `docs/specs/2026-06-21-ibudo-workspace-02-completion.md` |

## Layer 4: Core Interactive Surfaces

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `terminal.01` | libghostty Integration Decision And Build Path | Terminal | Complete | `docs/specs/2026-06-13-ibudo-terminal-01-design.md` |
| `terminal.02` | Local Terminal Pane Lifecycle | Terminal | Complete | `docs/specs/2026-06-13-ibudo-terminal-02-design.md`; `docs/plans/2026-06-13-ibudo-terminal-02.md`; `docs/specs/2026-06-13-ibudo-terminal-02-completion.md` |
| `terminal.03` | Terminal Config Sandwich | Terminal | Complete | `docs/specs/2026-06-16-ibudo-terminal-03-design.md`; `docs/plans/2026-06-16-ibudo-terminal-03.md`; `docs/specs/2026-06-16-ibudo-terminal-03-completion.md` |
| `settings-keymaps.04` | Config Watchers And Live Reload | Settings and Keymaps | Not started |  |
| `terminal.04` | Terminal Key And Clipboard Behavior | Terminal | Complete | `docs/specs/2026-06-18-ibudo-terminal-04-completion.md`; `docs/specs/2026-06-17-host-shortcut-policy-design.md`; `docs/plans/2026-06-17-host-shortcut-policy.md` |
| `settings-keymaps.05` | Leader Key Shortcut Sequences | Settings and Keymaps | Complete | `docs/specs/2026-06-22-ibudo-settings-keymaps-05-design.md`; `docs/plans/2026-06-22-ibudo-settings-keymaps-05.md`; `docs/specs/2026-06-22-ibudo-settings-keymaps-05-completion.md` |
| `terminal.05` | Terminal Metadata Signals | Terminal | Complete | `docs/specs/2026-06-18-ibudo-terminal-05-design.md`; `docs/plans/2026-06-18-ibudo-terminal-05.md`; `docs/specs/2026-06-18-ibudo-terminal-05-completion.md` |
| `ssh.01` | SSH Architecture Boundary | SSH | Complete | `docs/specs/2026-06-30-ibudo-ssh-01-design.md`; `docs/specs/2026-06-30-ibudo-ssh-01-completion.md` |
| `terminal-context.01` | Terminal Tool Context Architecture Boundary | Terminal Context | Complete | `docs/architecture-decisions/27-terminal-tool-context-and-capabilities.md`; `docs/architecture-decisions/28-tool-pane-navigation-and-local-integration-endpoint.md` |
| `ssh.02` | SSH Terminal Pane | SSH | Complete | `docs/specs/2026-06-30-ibudo-ssh-02-design.md`; `docs/plans/2026-06-30-ibudo-ssh-02.md`; `docs/specs/2026-06-30-ibudo-ssh-02-completion.md` |
| `ssh.05` | SSH Profile And OpenSSH Ownership Architecture Boundary | SSH | Complete | `docs/architecture-decisions/29-ssh-profile-storage-and-import.md`; `docs/architecture-decisions/34-openssh-owns-interactive-ssh-protocol-behavior.md`; `docs/architecture-decisions/35-keychain-backed-ssh-profile-credentials.md`; `docs/architecture-decisions/36-user-initiated-ssh-profile-secret-insertion.md` |
| `ssh.06` | SSH Profile Store And OpenSSH Config Import | SSH | Complete | `docs/specs/2026-07-11-ibudo-ssh-06-design.md`; `docs/plans/2026-07-11-ibudo-ssh-06.md`; `docs/specs/2026-07-11-ibudo-ssh-06-completion.md` |
| `ssh.08` | SSH Keychain Credential Store | SSH | Complete | `docs/specs/2026-07-18-ibudo-ssh-08-design.md`; `docs/plans/2026-07-18-ibudo-ssh-08.md`; `docs/specs/2026-07-19-ibudo-ssh-08-completion.md` |
| `ssh.09` | OpenSSH-Owned Trust And Evidence-Backed Lifecycle | SSH | Complete | `docs/specs/2026-07-16-ibudo-ssh-09-design.md`; `docs/plans/2026-07-16-ibudo-ssh-09.md`; `docs/specs/2026-07-16-ibudo-ssh-09-completion.md` |
| `ssh.10` | SSH Profile Login And Key-Passphrase Insertion | SSH | Complete | `docs/specs/2026-07-19-ibudo-ssh-10-design.md`; `docs/plans/2026-07-19-ibudo-ssh-10.md`; `docs/specs/2026-07-19-ibudo-ssh-10-completion.md` |
| `ssh.07` | SSH Profiles Panel And Profile Editing | SSH | Complete | `docs/specs/2026-07-16-ibudo-ssh-07-design.md`; `docs/plans/2026-07-16-ibudo-ssh-07.md`; `docs/specs/2026-07-16-ibudo-ssh-07-completion.md` |
| `ssh.11` | SSH Profile Administrator-Password Insertion | SSH | Complete | `docs/specs/2026-07-20-ibudo-ssh-11-completion.md` |
| `file-preview.01` | File Surface Boundary | File Tree and Preview | Complete | `docs/specs/2026-06-30-ibudo-file-preview-01-design.md`; `docs/specs/2026-07-01-ibudo-file-preview-01-completion.md` |
| `file-preview.02` | Local File Preview Pane | File Tree and Preview | Complete | Design: `docs/specs/2026-07-01-ibudo-file-preview-02-design.md`; Plan: `docs/plans/2026-07-01-ibudo-file-preview-02.md`; Completion: `docs/specs/2026-07-01-ibudo-file-preview-02-completion.md` |
| `composer.01` | Composer Ownership Model | Composer | Complete | `docs/specs/2026-07-06-ibudo-composer-01-design.md`; `docs/plans/2026-07-06-ibudo-composer-01.md`; `docs/specs/2026-07-06-ibudo-composer-01-completion.md` |
| `composer.02` | Basic Composer UI And Send Targets | Composer | Complete | `docs/specs/2026-07-06-ibudo-composer-02-design.md`; `docs/plans/2026-07-06-ibudo-composer-02.md`; `docs/specs/2026-07-06-ibudo-composer-02-completion.md` |
| `browser.01` | Browser Pane Policy | Browser | Complete | Accepted spec: `docs/specs/2026-07-06-ibudo-browser-01-design.md`. This spec serves as the completion document. |
| `browser.02` | Basic Browser Pane | Browser | Complete | Design: `docs/specs/2026-07-07-ibudo-browser-02-design.md`; Plan: `docs/plans/2026-07-07-ibudo-browser-02.md`; Completion: `docs/specs/2026-07-07-ibudo-browser-02-completion.md`; known restore-cycle WKWebView keyboard-focus follow-up remains outside `.02`. |
| `snippets.01` | Snippet Store And Model | Snippets | Complete | `docs/specs/2026-06-27-ibudo-snippets-01-design.md`; `docs/plans/2026-06-27-ibudo-snippets-01.md`; `docs/specs/2026-06-27-ibudo-snippets-01-completion.md` |
| `git-changes.01` | Git Service Foundation | Git and Changes | Complete | `docs/specs/2026-07-06-ibudo-git-changes-01-design.md`; `docs/plans/2026-07-06-ibudo-git-changes-01.md`; `docs/specs/2026-07-06-ibudo-git-changes-01-completion.md` |

## Layer 5: Context-Aware Services

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `storage-restore.02` | Structural Session Persistence | Storage and Restore | Complete | `docs/specs/2026-06-19-ibudo-storage-restore-02-design.md`; `docs/plans/2026-06-19-ibudo-storage-restore-02.md`; `docs/specs/2026-06-19-ibudo-storage-restore-02-completion.md` |
| `workspace.03` | Workspace Session Persistence | Storage and Restore | Complete | `docs/specs/2026-06-21-ibudo-workspace-03-design.md`; `docs/plans/2026-06-21-ibudo-workspace-03.md`; `docs/specs/2026-06-21-ibudo-workspace-03-completion.md` |
| `storage-restore.03` | Terminal And Pane Restore | Storage and Restore | Complete | `docs/specs/2026-06-22-ibudo-storage-restore-03-design.md`; `docs/plans/2026-06-22-ibudo-storage-restore-03.md`; `docs/specs/2026-06-22-ibudo-storage-restore-03-completion.md` |
| `command-system.05` | Local App Control Endpoint | Command System | Complete | `docs/specs/2026-07-02-ibudo-command-system-05-design.md`; `docs/plans/2026-07-02-ibudo-command-system-05.md`; `docs/specs/2026-07-02-ibudo-command-system-05-completion.md` |
| `terminal-context.02` | Resolved Terminal Context Snapshot | Terminal Context | Complete | `docs/specs/2026-07-03-ibudo-terminal-context-02-design.md`; `docs/plans/2026-07-03-ibudo-terminal-context-02.md`; `docs/specs/2026-07-03-ibudo-terminal-context-02-completion.md` |
| `terminal-context.03` | tmux Context And Palette Actions | Terminal Context | Complete | `docs/specs/2026-07-03-ibudo-terminal-context-03-design.md`; `docs/plans/2026-07-03-ibudo-terminal-context-03.md`; `docs/specs/2026-07-03-ibudo-terminal-context-03-completion.md`; `docs/specs/2026-07-04-ibudo-tmux-plugin-context-design.md`; `docs/plans/2026-07-04-ibudo-tmux-plugin-context.md`; `docs/specs/2026-07-04-ibudo-tmux-plugin-context-completion.md`; `docs/specs/2026-07-05-ibudo-tmux-auto-bootstrap-design.md`; `docs/plans/2026-07-05-ibudo-tmux-auto-bootstrap.md`; `docs/specs/2026-07-05-ibudo-tmux-auto-bootstrap-completion.md` |
| `terminal-context.04` | nvim Trusted Context And File Routing | Terminal Context | Complete | `docs/specs/2026-07-03-ibudo-terminal-context-04-design.md`; `docs/plans/2026-07-03-ibudo-terminal-context-04.md`; `docs/specs/2026-07-03-ibudo-terminal-context-04-completion.md` |
| `terminal-context.05` | Tool Movement Ownership And Helper Integration | Terminal Context | Complete | `docs/specs/2026-07-05-ibudo-terminal-context-05-design.md`; `docs/plans/2026-07-05-ibudo-terminal-context-05.md`; `docs/specs/2026-07-05-ibudo-terminal-context-05-completion.md` |
| `file-preview.03` | File Tree Panel Foundation | File Tree and Preview | Complete | Design: `docs/specs/2026-07-08-ibudo-file-preview-03-design.md`; Plan: `docs/plans/2026-07-08-ibudo-file-preview-03.md`; Completion: `docs/specs/2026-07-08-ibudo-file-preview-03-completion.md` |
| `file-preview.04` | File Watching And Preview Refresh | File Tree and Preview | Complete | Design: `docs/specs/2026-07-08-ibudo-file-preview-04-design.md`; Plan: `docs/plans/2026-07-08-ibudo-file-preview-04.md`; Completion: `docs/specs/2026-07-08-ibudo-file-preview-04-completion.md` |
| `file-preview.05` | Local Search And File Index | File Tree and Preview | Complete | Design: `docs/specs/2026-07-09-ibudo-file-preview-05-design.md`; Plan: `docs/plans/2026-07-09-ibudo-file-preview-05.md`; Completion: `docs/specs/2026-07-09-ibudo-file-preview-05-completion.md` |
| `git-changes.02` | Focused Repo Resolution | Git and Changes | Complete | Design: `docs/specs/2026-07-08-ibudo-git-changes-02-design.md`; Plan: `docs/plans/2026-07-08-ibudo-git-changes-02.md`; Completion: `docs/specs/2026-07-08-ibudo-git-changes-02-completion.md` |
| `git-changes.03` | Git Sidebar Panel | Git and Changes | Complete | Design: `docs/specs/2026-07-09-ibudo-git-changes-03-design.md`; Plan: `docs/plans/2026-07-09-ibudo-git-changes-03.md`; Completion: `docs/specs/2026-07-09-ibudo-git-changes-03-completion.md` |
| `git-changes.04` | Reusable Diff Renderer Host | Git and Changes | Complete | Design: `docs/specs/2026-07-18-ibudo-git-changes-04-design.md`; Plan: `docs/plans/2026-07-18-ibudo-git-changes-04.md`; Completion: `docs/specs/2026-07-20-ibudo-git-changes-04-completion.md` |
| `git-changes.05` | Changes Pane | Git and Changes | Complete | Design: `docs/specs/2026-07-20-ibudo-git-changes-05-design.md`; Plan: `docs/plans/2026-07-20-ibudo-git-changes-05.md`; Completion: `docs/specs/2026-07-23-ibudo-git-changes-05-completion.md` |
| `ports.01` | Local Port Detection Service | Ports | Complete | `docs/specs/2026-07-07-ibudo-ports-01-design.md`; `docs/plans/2026-07-07-ibudo-ports-01.md`; `docs/specs/2026-07-07-ibudo-ports-01-completion.md` |
| `snippets.02` | Snippets Panel And Palette Source | Snippets | Complete | `docs/specs/2026-06-27-ibudo-snippets-02-design.md`; `docs/plans/2026-06-28-ibudo-snippets-02.md`; `docs/specs/2026-06-28-ibudo-snippets-02-completion.md` |

## Layer 6: Cross-Surface Workflows

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `composer.03` | Paste Targeting And Snippet Sends | Composer | Complete | Completion: `docs/specs/2026-07-20-ibudo-composer-03-completion.md` |
| `composer.04` | File Preview Selection Chips | Composer | Complete | Design: `docs/specs/2026-08-26-ibudo-composer-04-design.md`; Plan: `docs/plans/2026-08-26-ibudo-composer-04.md`; Completion: `docs/specs/2026-08-26-ibudo-composer-04-completion.md` |
| `composer.05` | Diff Selection Chips | Composer | Complete | Plan: `docs/plans/2026-09-05-ibudo-composer-05.md`; Completion: `docs/specs/2026-09-05-ibudo-composer-05-completion.md` |
| `browser.03` | Browser Pane Actions | Browser | Complete | Design: `docs/specs/2026-07-20-ibudo-browser-03-design.md`; Plan: `docs/plans/2026-07-20-ibudo-browser-03.md`; Completion: `docs/specs/2026-07-21-ibudo-browser-03-completion.md` |
| `browser.04` | Port To Browser Workflow | Browser | Not started |  |
| `git-changes.06` | Git Refresh And File Watch Coordination | Git and Changes | Complete | Design: `docs/specs/2026-07-23-ibudo-git-changes-06-design.md`; Plan: `docs/plans/2026-07-23-ibudo-git-changes-06.md`; Completion: `docs/specs/2026-07-23-ibudo-git-changes-06-completion.md` |
| `git-changes.07` | History And Stash Workflows | Git and Changes | Complete | Design: `docs/specs/2026-07-28-ibudo-git-changes-07-design.md`; Plan: `docs/plans/2026-07-28-ibudo-git-changes-07.md`; Completion: `docs/specs/2026-07-28-ibudo-git-changes-07-completion.md` |
| `git-changes.08` | Branch Workflows | Git and Changes | Complete | Design: `docs/specs/2026-07-29-ibudo-git-changes-08-design.md`; Plan: `docs/plans/2026-07-29-ibudo-git-changes-08.md`; Completion: `docs/specs/2026-07-29-ibudo-git-changes-08-completion.md` |
| `git-changes.09` | GitHub PR Workflows | Git and Changes | Complete | Design: `docs/specs/2026-07-30-ibudo-git-changes-09-design.md`; Plan: `docs/plans/2026-07-30-ibudo-git-changes-09.md`; Completion: `docs/specs/2026-07-30-ibudo-git-changes-09-completion.md` |
| `git-changes.10` | Git Network Sync Workflows | Git and Changes | Complete | `docs/specs/2026-08-08-ibudo-git-changes-10-design.md`; `docs/specs/2026-09-13-ibudo-git-changes-10-completion.md` |
| `ssh.12` | Remote Capability Transport And Pane Launch Identity | SSH | Complete | Design: `docs/specs/2026-07-21-ibudo-ssh-12-design.md`; Plan: `docs/plans/2026-07-21-ibudo-ssh-12.md`; Completion: `docs/specs/2026-07-21-ibudo-ssh-12-completion.md` |
| `ssh.03` | Remote Cwd Tracking | SSH | Complete | Design: `docs/specs/2026-07-22-ibudo-ssh-03-design.md`; Plan: `docs/plans/2026-07-22-ibudo-ssh-03.md`; Completion: `docs/specs/2026-07-23-ibudo-ssh-03-completion.md` |
| `terminal-context.06` | Remote Tmux And Nvim Context Bridge | Terminal Context | Complete | `docs/architecture-decisions/33-remote-tmux-and-nvim-tool-bridge.md`; `docs/plans/2026-09-06-terminal-context-06.md`; `docs/specs/2026-09-13-ibudo-terminal-context-06-completion.md` |
| `activity-diagnostics.03` | Diagnostics Panel | Activity and Diagnostics | Complete | `docs/specs/2026-10-07-ibudo-activity-diagnostics-03-design.md`; `docs/plans/2026-10-07-ibudo-activity-diagnostics-03.md`; `docs/specs/2026-10-07-ibudo-activity-diagnostics-03-completion.md` |
| `ssh.04` | Remote Files Capability Reads | SSH | Complete | Plan: `docs/plans/2026-09-13-ibudo-ssh-04.md`; Completion: `docs/specs/2026-09-13-ibudo-ssh-04-completion.md` |
| `file-preview.06` | Remote File Tree And Preview | File Tree and Preview | Complete | [Evidence](2026-09-13-ibudo-file-preview-06-completion.md) |
| `terminal-context.07` | Remote Nvim To Ibudo File Routing | Terminal Context | Not started |  |
| `composer.06` | Remote File And Changes Comments | Composer | Complete | `docs/specs/2026-09-30-ibudo-composer-06-completion.md` |
| `ports.02` | Ports Panel | Ports | Complete | `docs/plans/2026-09-06-ibudo-ports-02.md`; `docs/specs/2026-09-06-ibudo-ports-02-completion.md` |

## Layer 7: Hardening, Packaging, Scale

| Task | Title | Track | Status | Evidence |
| --- | --- | --- | --- | --- |
| `activity-diagnostics.04` | Event Stream And CLI Diagnostics | Activity and Diagnostics | Not started |  |
| `command-system.06` | User-Facing CLI Implementation | Command System | Not started |  |
| `hardening.01` | Startup And Recovery Hardening | App Shell | Not started |  |
| `hardening.02` | Large Repo And Git Scale | Git and Changes | Not started |  |
| `hardening.03` | Surface UX Pass | App Shell | Not started |  |
| `hardening.05` | Terminal Mux Ownership And Scale | Terminal | Not started |  |
| `hardening.04` | Packaging And Distribution Readiness | App Shell | Not started |  |
