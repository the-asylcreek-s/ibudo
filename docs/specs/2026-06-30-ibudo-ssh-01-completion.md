# Ibudo SSH 01 Completion Evidence

Date: 2026-06-30

Task: `ssh.01` SSH Architecture Boundary

## Completed Scope

- Accepted `docs/specs/2026-06-30-ibudo-ssh-01-design.md` as the boundary spec for `ssh.01`.
- Defined system `ssh` as the owner of interactive SSH terminal sessions.
- Defined first-class SSH panes as distinct from local terminal panes that happen to run `ssh`.
- Defined remote cwd as structured SSH context, not a local path string.
- Separated app-owned helper/SFTP responsibilities from the terminal PTY.
- Made remote Git unavailable for day one unless a future remote Git service exists.
- Added host-key, agent, durable SSH option, and ephemeral transport boundaries.
- Routed downstream implementation to `ssh.02`, `ssh.03`, `ssh.04`, `file-preview.06`, and `hardening.05`.

## Evidence

- Design boundary: `docs/specs/2026-06-30-ibudo-ssh-01-design.md`.
- Catalog entry: `docs/specs/2026-06-02-ibudo-task-catalog.md`.
- Tracker update: `docs/specs/2026-06-02-ibudo-task-completion.md`.

## Verification

Documentation checks:

```sh
rg -n "TBD|TODO|FIXME|unclear|\\?\\?" docs/specs/2026-06-30-ibudo-ssh-01-design.md
perl -ne 'print "$ARGV:$.: trailing whitespace\n" if /[ \t]$/; print "$ARGV:$.: tab character\n" if /\t/;' docs/specs/2026-06-30-ibudo-ssh-01-design.md
git diff --no-index --check /dev/null docs/specs/2026-06-30-ibudo-ssh-01-design.md
```

Results:

- Placeholder scan found only the intentional `??` fallback operator in the remote cwd model.
- Whitespace scan printed no output.
- `git diff --no-index --check` exited cleanly after normalizing the expected no-index diff exit.

## Deferred Scope

- SSH pane launch, picker/actions, menus, and runtime host wiring remain `ssh.02`.
- Remote cwd tracking remains `ssh.03`.
- SFTP/helper file reads remain `ssh.04`.
- Remote file tree and preview remain `file-preview.06`.
- Remote Git, browser proxying, and terminal mux ownership remain out of scope.
