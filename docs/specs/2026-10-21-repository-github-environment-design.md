# Repository environments for GitHub

## Contract

GitHub operations use the exported environment of a fresh system login shell after entering the local repository/worktree root and running directory/prompt hooks. Credentials are anchored to that root, independent of the focused terminal's subdirectory or shell override. The first consumers are existing local GitHub workflows. Native Git and remote SSH execution are unchanged.

Ibudo continues to delegate authentication to `gh`. Environment tokens retain normal CLI precedence; without a token, the existing global stored login works through the normal configuration directory and credential store. An invalid token is an error, not a reason to switch accounts. Ibudo neither stores tokens nor reads credential files itself.

Temporary exports and aliases/functions from a terminal that launched Ibudo are outside the contract. Automatically configured exports and executable paths are supported. Initially supported login shells are zsh, bash, and fish. Unsupported shells produce an explicit environment error.

## Session baseline

- Derive HOME, USER, LOGNAME, and the login shell from the macOS user account.
- Start with a standard system PATH; accept a configured PATH from the actual launchd user session. Shell startup then owns the final PATH.
- Read an explicit set of configuration locations, locale, agent, proxy/certificate settings, and GitHub token variables from launchd, never from the app's arbitrary inherited environment. Include ZDOTDIR, GH_CONFIG_DIR, relevant XDG locations, SSH_AUTH_SOCK, LANG/LC variables, and upper/lowercase proxy variables.
- Obtain the temporary directory from the platform. Use a non-rendering terminal configuration for capture.
- Do not inherit previous repository activation state, Ghostty shell injection, shell startup sentinels, or arbitrary launch-terminal variables.
- Start the shell at the account home directory; enter the target root explicitly and fail if it cannot be entered. Configuration bootstrap locations supplied only through temporary exports are outside the contract.

## Resolution and execution

A small resolver owns baseline acquisition and shell capture. Shell adapters run normal login/interactive startup and the relevant directory/prompt hooks. The capture transport is separate from shell output, bounded, in memory, and never logged. Shell startup and descendants must be cancellable and time bounded. Shell scripts can conceal their own failures; Ibudo can reject explicit capture failures but cannot prove arbitrary startup script correctness.

One immutable environment snapshot is resolved lazily per workflow and shared by its commands and structured child tasks. A task-scoped root/context is an acceptable implementation seam because existing GitHub services discard local cwd for remote API requests; scope boundaries must always supply a local root. Missing scope on a rootless request fails closed. Independent workflows do not share long-lived snapshots. Repeated commands in one workflow do not rerun shell startup.

The command runner replaces the inherited environment completely, preserving removals. It resolves `gh` through the resulting PATH, with no hidden Homebrew/Nix fallback. Ibudo applies noninteractive, paging, diagnostic, and explicit-target controls after capture. Request output and environment capture never enter diagnostic previews.

## Freshness and recovery

Each refresh/action resolves anew. A mutation's final preflight and execution share one snapshot. Context changes cannot publish older account-dependent authority as current. Existing cached PR data may remain visible as stale; cached viewer permissions or merge authority must not authorize mutations. Account-sensitive authority is reacquired for actions.

New durable unresolved mutations retain their originating local root. Restart reconciliation resolves that root afresh. Legacy records without an unambiguous root remain unresolved rather than guessing credentials. Persist roots and operation identity only, never environment values or credentials.

Environment errors are distinguished from missing `gh`, absent authentication, and GitHub API errors. Loading failure never falls back to the app environment or another account. Successful capture without a token is normal and allows stored `gh` authentication.

## Acceptance

- Global stored login works without tokens, including custom GH_CONFIG_DIR/XDG_CONFIG_HOME.
- zsh/bash/fish configuration and hooks expose configured tools and repository exports.
- Two simultaneous repositories and two worktrees use independent snapshots.
- Launch-terminal tokens, paths, and activation state do not leak into another repository.
- Removal/rotation is observed on the next workflow, while one workflow stays consistent.
- Shell noise, malformed capture, startup failure, unsupported shell, timeout, and cancellation fail safely without exposing environment values.
- PR lists, details, checks, creation, checkout, close, merge, cleanup, and restart reconciliation retain the root context.
- Native Git behavior and existing mutation confirmation/reconciliation guarantees remain intact.

## Evidence and references

Local read-only probes confirmed that cwd alone does not load GH_TOKEN, while the configured system zsh entering this repository does. A clean baseline recovered gh, direnv, and XDG_CONFIG_HOME; the repository hook supplied GH_TOKEN. GitHub API and existing active-auth checks succeeded using the repository environment. These probes did not modify the app or expose token values.

- [GitHub CLI environment rules](https://cli.github.com/manual/gh_help_environment)
- [GitHub CLI authentication](https://cli.github.com/manual/gh_auth_login)
- [Zed shell capture](https://github.com/zed-industries/zed/blob/5adae449a366fd8f8f87d983287d95eab37e9488/crates/util/src/shell_env.rs)
- [Zed directory environment](https://github.com/zed-industries/zed/blob/5adae449a366fd8f8f87d983287d95eab37e9488/crates/project/src/environment.rs)
- [zsh hooks](https://zsh.sourceforge.io/Doc/Release/Functions.html)
- [Bash interactive behavior](https://www.gnu.org/software/bash/manual/html_node/Interactive-Shell-Behavior.html)
