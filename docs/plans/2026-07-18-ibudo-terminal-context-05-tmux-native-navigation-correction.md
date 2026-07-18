# terminal-context.05 tmux native navigation correction plan

## Scope

Implement the approved correction in the existing tmux navigation and command-runner boundaries. Work on the current branch without committing or publishing.

## Ownership map

- Modify: `Ibudo/Runtime/TerminalToolRuntimeCoordinator+TmuxNavigation.swift`
  Owns source movement, native command construction, result parsing, immediate provider state, and asynchronous reconciliation.
- Modify: `Ibudo/Tmux/TmuxCommandRunner.swift`
  Owns process completion and timeout handling.
- Test: `IbudoTests/RuntimeLaunchBootstrapNavigationTests+TmuxRouting.swift`
  Proves native directional selection, no-wrap fallback, compact confirmation, and foreground command count.
- Test support: `IbudoTests/RuntimeLaunchBootstrapNavigationTests.swift`
  Models the native transaction output without preselecting a geometric target.

## Task 1: Native no-wrap source movement

**Goal:** Replace synchronous preflight, explicit target selection, and synchronous confirmation with one native tmux transaction.

**Contract delta:**

- Use the cached active window as the command target so tmux resolves its current active pane at execution time.
- Let tmux gate on `pane_at_left/right/top/bottom` and select with the corresponding native direction flag.
- Parse a compact `edge|pane-id` or `moved|pane-id` result.
- Treat `edge` as `.toolEdge`; treat a valid `moved` result as `.handledMovement`.
- Update active-pane fields from the confirmed pane and enqueue a full refresh.
- Keep zoom handling, failures, broker order, and target-entry selection unchanged.

**Required evidence:**

- Add a regression test that fails against exact geometric selection and requires a native directional flag on the active window.
- Add assertions that the common foreground path contains one select transaction and no list commands.
- Run `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests` with code coverage disabled by the recipe.

**Replan if:** tmux command output cannot distinguish the pre-gated edge from a native movement in one process.

## Task 2: Event-driven process completion

**Goal:** Remove the fixed 10 ms polling quantum from every tmux command.

**Contract delta:**

- Wait for `Process` termination through a completion signal.
- Preserve executable validation, stdout/stderr capture, error mapping, and timeout termination.

**Required evidence:**

- Run the focused navigation tests and the existing tmux component tests.
- Rebuild `IbudoDebug.app`.
- Run repository `file_length` lint and confirm zero errors.

**Replan if:** Foundation process termination cannot be coordinated without blocking pipe drainage or leaving a timed-out process alive.

## Final verification

- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapNavigationTests`
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTmuxTests`
- `swiftlint lint --no-cache --only-rule file_length`
- Rebuild `IbudoDebug.app` using the shared DerivedData workflow.
- Inspect the diff for Neovim or target-entry changes; there must be none beyond test support required by the source-movement transaction.
- Runtime feel and the remembered lower-pane scenario remain user-owned acceptance checks.
