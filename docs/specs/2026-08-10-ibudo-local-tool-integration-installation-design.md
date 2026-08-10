# Local Tool Integration Installation

Date: 2026-08-10

## Goal

Give `ibudo.nvim` and `ibudo-tmux` stable local paths outside the application
bundle while keeping release and debug integration copies isolated.

The integration implementations remain unchanged. This work changes only where
the existing files are installed, refreshed, and loaded from.

## Current State

The canonical integration sources live under:

```text
Ibudo/tool-integrations/ibudo.nvim
Ibudo/tool-integrations/ibudo-tmux
```

Both application targets already copy `Ibudo/tool-integrations` into their
application resources. Local tool configuration currently has to reference an
application bundle or DerivedData path. Those locations are unstable across
installation, removal, and development builds.

There is no local installer for these resources. Existing SSH bootstrap code
installs `ibudo-remote` and remote shell integration, but local and remote SSH
installation are outside this design.

## Decision

Keep `Ibudo/tool-integrations` as the canonical source and keep bundling it in
both application products. On application launch, install the bundled files into
one of two stable local destinations:

```text
~/.ibudo/integrations/
  ibudo.nvim/
  ibudo-tmux/
  dev/
    ibudo.nvim/
    ibudo-tmux/
```

`Ibudo.app` owns only the two integration directories directly under
`~/.ibudo/integrations`. `IbudoDebug.app` owns only the two directories under
`~/.ibudo/integrations/dev`.

There are no version directories, generated version names, `current` links, or
configuration changes per build.

## Installation Contract

Application startup resolves the bundled source root from
`Bundle.main.resourceURL/tool-integrations` and selects the release or debug
destination from the running application product.

For each of `ibudo.nvim` and `ibudo-tmux`, installation must:

1. Validate that the bundled source is a real directory containing only regular
   files and directories.
2. Create missing Ibudo-owned destination directories without traversing
   symbolic links.
3. Compare the source and installed trees by relative path, file contents, and
   executable permission.
4. Do nothing when the installed tree already matches.
5. Copy a changed tree into a private sibling staging directory.
6. Verify that the staged tree matches the bundled source.
7. Replace only that integration's destination directory.
8. Remove temporary artifacts after success or failure.

Replacement is atomic per integration. A failed update leaves that integration's
previous installed tree intact. Failure to install one integration does not
delete or rewrite the other integration or the other application channel.

Installed files preserve the bundled executable distinction so the tmux entrypoint,
helper, and scripts remain executable. Exact mirroring removes stale files from a
previous installation.

## Startup And Failure Behavior

Installation is best effort and occurs before normal runtime composition.

- A successful refresh produces no user-visible UI.
- An unchanged installation performs no writes.
- A missing or invalid bundled source records a bounded warning and does not
  prevent Ibudo from launching.
- A blocked or failed destination update records a bounded warning and preserves
  the previous installed tree.
- Application-hosted tests do not write to the real user's integration directory;
  installer behavior is exercised against temporary homes in SwiftPM tests.

Diagnostics identify only the channel, integration name, and bounded result.
They do not include home-directory paths, temporary names, file contents, or raw
filesystem errors.

## Loading Contract

User-owned configuration may load the stable paths:

```text
Release nvim: ~/.ibudo/integrations/ibudo.nvim
Release tmux: ~/.ibudo/integrations/ibudo-tmux/ibudo.tmux
Debug nvim:   ~/.ibudo/integrations/dev/ibudo.nvim
Debug tmux:   ~/.ibudo/integrations/dev/ibudo-tmux/ibudo.tmux
```

Ibudo does not edit Neovim, tmux, shell, package-manager, or dotfile
configuration. Changing a local configuration between release and debug remains
an explicit user action.

Installing files does not start or restart Neovim, source tmux configuration,
reload a plugin, change a tmux server, or alter active tool state.

## Ownership

| Area | Responsibility |
| --- | --- |
| `Ibudo/tool-integrations` | Canonical integration contents; unchanged by this work. |
| App resources | Transport the canonical integration contents in both products. |
| `IbudoTerminalRuntime` | Compare, stage, validate, and replace local installed copies. |
| `Ibudo` startup composition | Select release or debug and invoke installation best effort. |
| User configuration | Choose the stable release or debug load path. |

## Exclusions

This work does not:

- modify any file under `Ibudo/tool-integrations`;
- change nvim or tmux integration behavior, protocols, hooks, options, or
  capabilities;
- change tmux server, socket, session, or process behavior;
- add remote installation or change `ibudo-remote`;
- add version directories, retention, rollback history, or update UI;
- automatically edit user configuration;
- remove bundled application resources.

## Verification

Automated coverage must prove:

- release and debug resolve to the required distinct destinations;
- first installation copies both integration trees;
- unchanged contents produce no replacement;
- changed contents replace only the selected integration and channel;
- stale destination files are removed;
- executable permissions are preserved;
- staged-copy or replacement failure preserves the previous installed tree;
- symbolic-link and unsupported-file inputs fail closed;
- application-hosted tests skip real-home installation;
- bundled release and debug application resources still contain both canonical
  integration trees.

Existing nvim and tmux smoke suites must continue to pass against the canonical
source trees. A final source diff must confirm that no file under
`Ibudo/tool-integrations` changed.

Manual acceptance is limited to launching each application product, inspecting
its installed channel, and loading the chosen stable path in a newly started or
explicitly reloaded tool. Existing running tools are not restarted by this work.
