# Local server in full Ibudo implementation plan

Status: historical prototype plan, superseded by the bundled-server implementation. Both Ibudo and IbudoDebug now use the server for every local pane; the lab targets, direct local-shell path, tmux comparison backend, and appearance-file startup option have been removed. Current behavior is documented in [the local protocol](../../TerminalServer/PROTOCOL.md) and [the restore model](../architecture-decisions/03-persistence-and-restore-model.md). The original plan below records the earlier isolation and compatibility requirements.

Goal: Run the actual Ibudo app with independent local server-owned terminals across tabs, panes and splits, in an isolated IbudoServerLab build.

Architecture: Keep the current workspace, pane, command, metadata, configuration and persistence machinery. Add an optional local-server transport behind GhosttyTerminalRuntimeAdapter; production targets keep .exec. The local server identifies terminals by stable pane identity and survives app exit. Remote transport and managed SSH changes are excluded.

## Ownership and sequence

1. Server: generalize Prototypes/TerminalServer/server from one terminal per backend to independent terminal IDs. Accept initial cwd/environment/appearance, preserve existing attachment behavior, support explicit termination, status and real exit events. Preserve standalone lab compatibility. Verify multiple IDs, reconnect, resize isolation, exit and termination with actual PTYs.
2. Adapter: add a local-server session/connection in IbudoTerminalRuntime, reuse the existing native view, delegates, input and real configuration pipeline. Attach after actual grid acknowledgment; detach renderer disposal, terminate only intentional closes. Preserve metadata and shell integration. Export resolved terminal colors from the native config to canonical parser defaults.
3. App isolation/composition: add IbudoServerLab target, unique bundle/storage/diagnostics/settings paths and controlled launcher. Gate adapter selection to this target. Bundle its server and dependencies. Do not write to production Ibudo or IbudoDebug state.
4. Full product verification: exercise multiple tabs and nested splits, independent PIDs/output/CWD, focus input, resizing, switching/hiding/rearranging panes, intentional close, nonterminal panes, and configuration reload. Restart app with server alive and verify saved layout plus stable pane-to-process binding, with no duplicate shells. Preserve machine-readable evidence and screenshots.
5. Review: quality reviewer checks lifecycle, identity, isolation and evidence; address confirmed defects before completion.

## Contracts

- Each persisted PaneContentID identifies exactly one local terminal in this isolated server namespace.
- Repeated attachment never creates another process for an existing ID. Attach supplies startup cwd/environment only for creation.
- View removal, tab switches and app quit detach; explicit user pane/tab deletion terminates its terminal. Close confirmations remain part of the existing UI policy.
- Server owns PTY bytes, dimensions, canonical parser, query replies and exit status. Client owns native presentation, focus and input routing.
- Server restart recovery and remote behavior are not claimed by this slice.
- No commits. Use shared DerivedData. Regenerate project for membership changes. Run targeted checks and required repository file_length lint; no threshold changes.

## Evidence gates

- Server tests prove independent IDs, idempotent reattach, resize and close isolation, detached output and real exit reporting.
- Build the isolated full app; validate unique paths and bundle identity before launch.
- Actual UI interactions and runtime diagnostics establish tab/split routing, lifecycle and restoration. Tests alone are insufficient for UI acceptance.
- Quality review has no remaining blocking findings; report any limitations explicitly rather than treating an unobserved path as passing.
