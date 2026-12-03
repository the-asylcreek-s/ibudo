# IBD-383 · Track usage of every feature to find hotspots

Source review of Ibudo `40f2eccd` (`research-feature-usage-tracking`, based on `main`) plus primary-source reading of other tools. No app was launched and no production data (`~/Library/Application Support/Ibudo`, `~/Library/Logs/Ibudo`) was read. Statements marked **Hypothesis** are not verified at runtime.

## Summary and recommendation

Ibudo is already close to a single funnel. Nearly every user-visible entry point (shortcut, menu, palette, tab strip, Git panel, SSH UI, control socket) ends in `RuntimeLaunchBootstrap.dispatchWithTrace` / `dispatchWithTraceAsync`, which takes a **`source: String`** and writes a trace span with `action.id` + `action.source` (`Ibudo/RuntimeLaunchBootstrap.swift:667-710,771-779`). That is the hook. What is missing is a durable, aggregated store: the trace file keeps 7 days, the activity log records only failures, and the palette's `command_usage` table is a single counter per action that exists to rank palette rows.

Not covered by that funnel: buttons and gestures that never build an `ActionRequest` (branch pickers, Retry, alert buttons, `onTapGesture`), and the leader-vs-direct-key distinction for shortcuts.

**Recommendation — build first (≈150-250 lines, no UI work in the hot path):**
1. A new table `action_usage_daily (day, action_id, source, count)` in `client.sqlite` (the viewer-side DB that already owns `command_usage`), written from `dispatchWithTrace(Async)` on `.succeeded` only, **on the viewer**, off the main thread, batched in memory and flushed every ~30 s / on quit.
2. A read-only report: a palette action `usage.report` that opens a Settings page (or writes Markdown) with three lists: top actions by entry point, **"run from palette/menu/buttons ≥ N times with no shortcut"**, **"bound shortcuts used 0 times in 30 days"**.
3. Defer the keymap heatmap, leader-sequence granularity and raw UI buttons until the first report shows whether the numbers are interesting. The heatmap is the fun part, but the two lists above are what actually find hotspots.

Don't touch `command_usage` (palette ranking would change if shortcut uses leaked into it) and don't record terminal input.

## Current state (confirmed in code)

| Question | Answer | Evidence |
|---|---|---|
| Is there one dispatch point? | **Almost.** `ActionDispatcher.dispatch/dispatchAsync` is the struct every path reaches, but it is constructed in several places (`ToolOpenRuntime.swift:209`, `ForwardedWorkspaceGraph.swift:439-492`) and has a `route` hook that diverts forwarded actions to the owner. The better funnel is one level up: `dispatchWithTrace(Async)`, which wraps every dispatch with a span and activity append. About 25 call sites pass it a `source`. | `IbudoCommands/ActionDispatcher.swift:46-89`, `Ibudo/RuntimeLaunchBootstrap.swift:667-769`, `Ibudo/CommandRoutingLaunchBootstrap.swift:740-800` |
| Does the request carry its entry point? | **No.** `ActionRequest` is `id` + `payload` only. The entry point travels as the `source` string argument to `dispatchWithTrace`, not on the request. | `IbudoCore/Actions/ActionContracts.swift:24-32` |
| Existing `source` values | `shortcut` (direct **and** leader), `menu`, `command_palette`, `local_control`, `workspace_switcher`, `workspace_tab_strip`, `workspace_tab`, `native_tab_selection`, `native_tab_button`, `composer_drawer`, `ssh_ui`, `browser_pane`, `file_preview_pane`, `file_preview_chooser`, `pane_surface`, `snippets_panel`, `git_panel`, `git_branch_modal`. Free-form strings, no enum. | grep `source: "…"` in `Ibudo/` (list above); shortcut: `CommandRoutingLaunchBootstrap.swift:443-447`; palette: `CommandPalette.swift:496-500,560-564` |
| Control socket / CLI / nvim plugin | All arrive as `local_control`; CLI and nvim are not distinguished (`sourceTool` exists but is only used for transfer approval). | `Ibudo/RuntimeLaunchBootstrap+LocalControl.swift:29-45`, `LocalControlDispatchBridge.swift:153-162` |
| ⌘K row actions | **Hypothesis:** dispatched through the same palette dispatch closure (`source: "command_palette"`), so they cannot be told apart from the main row Enter. `openActionList` is `CommandPaletteController.swift:708`; I did not trace the action-list Enter path. | |
| Palette usage counts | `command_usage(action_id PK, use_count, last_used_at)` in `client.sqlite`. Written only by the palette: `CommandPaletteController.recordUsageIfNeeded` → `CommandUsageScoreCache.record` → `CommandUsageStore.recordUse` (one upsert, then reloads **all** scores). Used for ranking as `frecencyScores` (`min(count,10)*10 + 100 − hoursSinceLastUse`). Skips secret-insertion actions. Shortcuts, menu and buttons do not write it. | `IbudoStorage/CommandUsage/CommandUsageStore.swift:18-91`, `CommandPaletteController.swift:573,630,702-706`, `…+CommandPalette.swift:416-423,837-899`, schema `InitialSchemaMigration.swift:129-141` |
| Runtime trace | NDJSON `~/Library/Logs/Ibudo/runtime.trace.ndjson`, rotated; retention **7 days** (`runtimeLogRetentionDays`, configurable 0…365), hard limit 16 rotated files. Each dispatch writes an `action.dispatch` span with `action.id`, `action.source`, window/tab/pane ids. Skipped for `composer.send` and secret insertion. | `IbudoDiagnostics/DiagnosticsPathResolver.swift:15-21`, `RuntimeTraceContracts.swift:154-164`, `IbudoConfigLoader.swift:195-198`, `RuntimeLaunchBootstrap.swift:677-686` |
| Activity history | `activity_events` in SQLite, pruned to **10,000 events / 30 days**. `recordDispatchResult` returns early on `.succeeded` — only unavailable, confirmation-required and failed dispatches are stored. Schema has `action_id`, `pane_id`, `cwd`, `repo_path`, `host_alias`: not suitable for usage counts (success not recorded; carries paths). | `IbudoCore/Diagnostics/ActivityEventContracts.swift:203-207`, `CommandRoutingDiagnostics.swift:8-20`, `InitialSchemaMigration.swift:149-178` |
| Where a shortcut is resolved | `ShortcutRouter.preLeaderRoute` returns `.dispatch(binding.request, ctx)` after `map.binding(for:in:)`. Leader sequences resolve in `routePendingLeader` (`leaderBinding(for:)`, three `.dispatch` return sites). The decision enum carries **only** the `ActionRequest` and context — not the key or sequence pressed. The monitor then calls `dispatchRoutedAction(... source: "shortcut")`. `ResolvedShortcut` / `ResolvedLeaderShortcut` do hold `shortcut` / `sequence` + `context`. | `IbudoCommands/ShortcutRouter.swift:64-70,213-290,292-405`, `ShortcutResolutionModels.swift:4-35`, `CommandRoutingLaunchBootstrap.swift:429-464` |
| Forwarded workspaces | The viewer runs `dispatchWithTrace` for the user's gesture, then `ActionDispatcher.route` hands off to `RemoteServersRuntime.actionRoute` → `ForwardedWorkspaceGraph.dispatch` for the owner. So viewer-side recording sees one event per user intent regardless of target. The owner's local dispatcher sees the forwarded call but cannot tell it from a local one (**Hypothesis**; not traced). | `Ibudo/RuntimeComposition/RemoteServersRuntime.swift:63-90` |
| Storage homes | `client.sqlite` (GUI app: `command_usage`, GitHub cache, file search; one migration `viewer_initial_schema`, so a version 2 is a small addition) and `server.sqlite` (server-owned). | `IbudoStorage/ClientDatabase.swift:3-6,57-66`, `DatabasePathResolver.swift:4` |
| Project stance | "No telemetry" / "No telemetry is sent out of the app." Local-only counts are consistent with that; anything leaving the machine is not. | `docs/ibudo-decisions.md:219`, `docs/architecture-decisions/13-activity-log-and-diagnostics-architecture.md:12` |

### UI that never dispatches an action

`Button(` appears 216 times across `Ibudo/` + `IbudoAppShell/` (57 files), plus 23 `.keyboardShortcut`, 6 `.onTapGesture`, 2 `.contextMenu`. Many buttons already route through an action (`GitPanelNativeDiffList.swift:357-358` → `git.open_diff_pane`; Git panel, tab strip, SSH UI all use `source:` values). The ones that do not are local view state:

- Branch scope picker rows, "Compare snapshots directly" (`GitBranchScopeBar.swift:174-256`), diff "Retry" (`NativeDiffPaneView.swift:111`), revert confirm / cancel / OK alerts (`NativeDiffPaneView.swift:54-62`, `GitPanelNativeDiffList.swift:102-109`), sheet buttons in Settings and SSH editors.

Counting these means touching each closure. A cheap, uniform way is a `UsageRecorder.record(surface: "git.branch_scope.choose")` call per site (~1 line each, ~40-80 sites **estimated**, not counted), or a `.trackedButton("id")` modifier. This is the part that does not pay off early: most of these are navigation inside a screen, not features you would optimise or bind a key to. Recommended: do not instrument by default; add a call only where the first report shows a gap.

## How others do it

| Tool | What is counted | Shown how | Storage / privacy | Source |
|---|---|---|---|---|
| ZSA Keymapp heatmap | Key presses, per key, **per layer**; also hand split | Keys on the layout coloured by frequency; most-used keys list; ZSA says it helps move keys to stronger fingers | "Personalized and always local" per ZSA's page; I found no official schema doc. A third-party script reads counts from Keymapp's DB, so it is a local database | [zsa.io/keymapp](https://www.zsa.io/keymapp), [AlexKrupa/qmk-keymap](https://github.com/AlexKrupa/qmk-keymap) |
| Vibemapp (Keymapp-style, Hyprland) | Counts per key, layer and app; **opt-in** | Heatmap for today / 7 days / all time, top-keys list, finger/hand load insight page | "Only counts are stored, never what you typed" | [AlbertFlindt/vibemapp](https://github.com/AlbertFlindt/vibemapp) |
| Emacs `keyfreq` | Command invocations (not keystrokes); a fork also stores the key sequence that invoked each command and offers `keyfreq-where-is` | `keyfreq-show` table; `keyfreq-excluded-commands` to skip noisy commands such as `self-insert-command` and cursor moves | Local file, autosaved. The README I could fetch did not state path or privacy | [dacap/keyfreq](https://github.com/dacap/keyfreq), [suliveevil fork](https://github.com/suliveevil/keyfreq) |
| JetBrains IDEs | Feature usage events; **Productivity Guide** lists feature, group, times used, last used and highlights features never tried | Local table in the IDE (Productivity Guide). Separate anonymised sharing is opt-in on release builds | Events logged locally under `event-log-data/logs/FUS`; predefined schemas; no search inputs or code; user IDs hashed. (Productivity Guide description is from a search summary; the page itself I could not fetch.) | [Data Sharing](https://www.jetbrains.com/help/idea/settings-usage-statistics.html), [Productivity Guide](https://www.jetbrains.com/help/idea/productivity-guide.html) |
| Raycast | Per-command frecency; per-query learning (third-party claim, not official) | Ranking only; **Reset Ranking** per command in the ⌘K panel. Frecency is the **lowest** ranking factor after alias and title match | Not published | [Search Bar manual](https://manual.raycast.com/search-bar), [useFrecencySorting](https://developers.raycast.com/utilities/react-hooks/usefrecencysorting) |

What informs our design:
- Everyone counts **commands/actions**, not text. Keymapp and Vibemapp store counts only; JetBrains uses fixed schemas.
- The useful outputs are lists (JetBrains "never used", keyfreq top-N, Keymapp top keys), with the layout heatmap as presentation on top.
- Keymapp's per-layer split maps onto our **keymap contexts** (`KeymapContext`) and Vibemapp's per-app split onto our per-source / per-surface split.
- Frecency for ranking and long-horizon counts are different jobs. Raycast keeps usage as a weak ranking signal. Our `frecencyScores` caps the count at 10 so it cannot serve as a statistic.
- I did not research VS Code, Vim/Neovim plugins or macOS Screen Time; none changed the design questions here.

## Options

### 1. Where to hook

| Option | What it gets | Cost in our code | Risk |
|---|---|---|---|
| **A. `dispatchWithTrace(Async)` (recommended)** | One call after the result. Has `request.id`, `source`, `.succeeded`, `context`. Covers ~25 call sites with no change to them. Records before the forwarded `route` diverts, so a forwarded action is counted once on the viewer. | ~20 lines in `RuntimeLaunchBootstrap.swift` + a recorder injected through `ActionDispatchTraceContext` (`ActionRuntimeTracing.swift:14-31`), which is already threaded to every site. | Calls built without a `tracing` context (default `ActionDispatchTraceContext()`) have no recorder; **Hypothesis**: the default-initialised sites (e.g. `local_control` at `RuntimeLaunchBootstrap+LocalControl.swift:39-45` passes only a trace recorder) need the recorder added. Count these sites first. Direct `dispatcher.dispatch` calls (`WorkspaceTabComposerActions.swift:119`, `IbudoRuntime.swift:208`, `Upload…:128`, `ImagePaste:74-76`, `ForwardedWorkspaceGraph`) bypass it. |
| B. `ActionDispatcher.dispatch` | Catches the bypassing direct calls too. | ~15 lines, but `ActionDispatcher` is `Sendable`, in `IbudoCommands` (no storage dependency), and has no `source`. Would need an observer like `availabilityRejectionObserver` plus a source on the request. It also sees the owner's re-dispatch of forwarded actions. | Double counting for forwarded; no entry point without changing `ActionRequest` (touches every test). |
| C. Per-entry-point instrumentation | Exact surface for UI-only buttons. | One line per site, 40-80 sites **(estimated)**. | Drifts as new UI is added; easy to forget. |
| Both A + C | | A first; C only where a gap is shown. | |

Recommendation: **A**, and C only for gaps. Leave B alone.

### 2. What to store

- **Daily counts**: `action_usage_daily(day TEXT, action_id TEXT, source TEXT, binding TEXT NULL, count INTEGER, PRIMARY KEY (day, action_id, source, binding))`. Upsert-increment. Day is local-date `YYYY-MM-DD`.
- **Size**: ~156 distinct built-in action IDs today (count of unique `id: "…"` literals in `IbudoCommands/BuiltIn*.swift`; **approximate**). If every action were used from 3 sources every day, that is ~170k rows/year (~10 MB). Realistically 50-60 actions × 2-3 sources ≈ 40-60k rows/year. Keep forever; add a prune only if it ever matters.
- **Raw events** (timestamp per event): answers "what do I do in sequence" and "time of day", but is ~1000s of rows per day, needs retention and invites paths/payloads. Not needed to find hotspots. Defer. The 7-day trace already covers short-term debugging.
- **Payloads**: never. Record `action_id` only. Dynamic palette rows (files, branches, SSH profiles) share dispatch commands; the palette's existing `usageID` logic (`CommandPaletteController.swift:705`) already maps them to the row, so for usage counting record the **action ID of the underlying command**, not the file/branch/profile name. Skip secret-insertion actions like the existing code does.
- **Storage**: `client.sqlite`, new migration version 2 next to `command_usage`. Same database, same recovery path, no new file. A separate file is not justified. `server.sqlite` is wrong: usage is viewer-side behaviour.
- **Write path**: do not reuse `CommandUsageScoreCache.record`, which does a write plus a full reload per use. Use an in-memory `[Key: Int]` accumulator on the main actor (a dictionary increment) flushed by a background task. Dispatch cost is one dictionary update.
- **Binding**: store `NULL` in v1. Phase 2 puts the pressed `shortcut` / leader `sequence` string in it (see 3).

### 3. Presentation

| View | Needs | Cost | Value |
|---|---|---|---|
| **Top actions by source** (table) | counts only | ~100 lines SwiftUI in Settings, plus a store query | Direct answer to "what do I use most" |
| **Mouse/menu/palette actions with no shortcut** | counts + effective keymap (`EffectiveShortcutMap.sortedBindings`) | ~40 lines on top | Lists candidates to bind. Highest value per line |
| **Bound shortcuts never used (30 days)** | same | ~30 lines | Finds dead bindings and mismatched muscle memory |
| **Per-surface breakdown** (git panel vs tab strip vs menu) | `source` | free once the table exists | Shows which surfaces earn their space |
| **Keymap heatmap** | per-key count, a layout drawing, context filtering | Drawing the user's actual keymap: ~200-300 lines (key grid, leader trees, per-context filter); needs **binding** recorded (phase 2) or per-action counts mapped to the current binding at report time | Keymapp's headline feature. Only meaningful for shortcuts and leader sequences; most of our usage is not key-shaped. Defer |

Where it lives: a Settings page ("Usage") plus a palette action to open it. Settings is where the keymap and config already live (`Ibudo/Settings/SettingsRootView.swift`). A palette scope would suit "run again" more than analysis. An exported Markdown report is the cheapest first output (no UI), and fits the user's workflow of reading text; **it can be the first slice if the Settings view is more than wanted.**

Heatmap on leader sequences needs the router to say which sequence fired. The `ShortcutRouteDecision.dispatch` case would gain a `trigger` (the `shortcut` or `LeaderSequence`), touching ~5 return sites in `ShortcutRouter.swift` and the consumers (`CommandRoutingLaunchBootstrap.swift:429`), plus `ShortcutRouterSwiftPMTests` equality checks. About 60-100 lines with test updates. **Alternative without touching the router:** at report time map each action to its current binding in the effective map. This is wrong only when the keymap changed in the window or an action has several bindings, which is rare for a single user. Use that first.

### 4. Privacy and performance

- Store action ID, entry-point string, day, count. No payload, cwd, repo path, pane/window ids, file or branch names, command text, or terminal input.
- Terminal typing goes to libghostty and never reaches `dispatchWithTrace`; the shortcut path returns `.terminalPassthrough` for non-bound keys (`ShortcutRouter.swift:285-286`). Counting dispatches therefore adds **nothing** to terminal input latency. Do not instrument `AppShortcutMonitor.handle` for every key event.
- Failed / unavailable / confirmation-required results are not counted as uses. Unavailable counts ("pressed a key that did nothing") could be a later signal, but that overlaps `activity_events`.
- Expose a "Reset usage data" action; the data is the user's own and lives next to the other app data, never leaves the machine.

### 5. Forwarded workspaces

| Choice | For | Against |
|---|---|---|
| **Viewer only (recommended)** | The viewer is where the user's gesture happens; one count per intent; the entry point is known | The owner Mac learns nothing about its own usage when driven remotely (the user is the same person) |
| Owner only | Counts what the owner executed | Entry point is lost (forwarded call); local actions need a second store on `server.sqlite` |
| Both | Complete | Double-counting; two schemas; no consumer |

Single user: viewer only. Record the target (`local` / `forwarded`) as a dimension only if the first report needs it (**Hypothesis**: it will not).

## Risks

- **Source strings are free-form** and 25+ sites own them. A typo splits a series. Mitigation: map to a small `UsageSurface` enum at record time (unknown → `other`), ~25 lines.
- **Default tracing context**: sites that pass `ActionDispatchTraceContext()` with no recorder are silently uncounted. Add a test that every `source:` value in the repo appears in a recorded fixture, or register the recorder in the default.
- **Counting changes behaviour**: if usage counts later feed ranking they will skew frecency. Keep `command_usage` for ranking; this is a separate table on purpose.
- **Observer effect**: a stats page invites optimising counts instead of workflows. The "no shortcut" list is a suggestion list, not a target.
- **SwiftLint `file_length`**: the Settings page and recorder should be new files, not appended to `RuntimeLaunchBootstrap.swift` (already hosts the dispatch plumbing).

## Recommendation

Build the funnel recorder (A) + daily table in `client.sqlite` + the two lists ("used without a shortcut", "bound but unused"). Ship the first report as a palette action that opens a simple Settings page (or a Markdown export if less UI is preferred). Wait for a few weeks of data before building the heatmap; the two lists decide whether the heatmap is worth drawing.

Pre-work that costs nothing and tells us if it is worth it: **aggregate the existing 7-day trace** by `action.id` × `action.source` (`jq` over `runtime.trace.ndjson`, attributes only) — it has everything except >7 days and leader-vs-direct. **Hypothesis:** the trace already shows the hot 10 actions. I did not run this because it reads production logs.

## Open questions for the user

1. Is a Settings page wanted, or is an exported Markdown report enough for the first slice?
2. Should **leader-vs-direct-key** be distinguished from the start (router change, ~60-100 lines), or is the action-to-current-binding mapping enough?
3. Do you want UI-only buttons (branch picker, retry, alert buttons) counted at all, or only anything that runs an action?
4. Count only successful runs, or also "unavailable" (pressed something that did nothing)?
5. Is it OK to run the `jq` aggregation over the production trace file for the evidence step? I did not.
6. Keep usage forever, or cap (say, 2 years)? ~60k rows/year says forever is fine.
7. Should debug builds (`IbudoDebug`, own storage namespace) record usage at all? Suggest no, so test runs do not pollute the numbers.

## Not verified

- Whether every `dispatchWithTrace` call site that matters passes a recorder-capable `tracing` context (only sampled).
- ⌘K row-action dispatch path and its `source`.
- Whether `action.dispatch` spans are ever sampled or dropped under load.
- The ~156 action count and the 40-80 UI-only button sites are estimates from grep.
- Keymapp's exact storage schema (not documented in what I found) and the JetBrains Productivity Guide page (taken from a search summary).
- Owner-side view of forwarded dispatches.

## Left for cleanup

Nothing. No directories created, no temporary files, no build artifacts.
