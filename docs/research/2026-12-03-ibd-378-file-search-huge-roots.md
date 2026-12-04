# IBD-378 · File search in huge roots (`~`)

Source review of Ibudo `3d4d2267` (`main`) plus primary-source reading of other tools. No app was launched. Statements marked **Hypothesis** are not verified at runtime.

## Summary and recommendation

A terminal in `~` produces a file index that always hits a limit. The scanner is depth-first with a 50,000-record / 5 s budget, so what ends up searchable is whatever the first-visited directories contained, not a fair slice of the home folder. The index is built when the tab's root reconciles, whether or not the user ever searches files, and it is rebuilt on file-system events under the root.

The "index error" is most likely not an error status. Hitting a limit gives `.limited`, which the code treats as a successful index (`FileSearchRebuildCoordinator.swift:407-414`). The only user-visible text I found is the palette note **"Index limited in ~. Some files were not searched."** (**Hypothesis** that this is what the user saw; a screenshot settles it.)

**Recommendation:** build first a small change in two parts:
1. **Shallow-first (breadth-first) scanning** in both scanners (Swift and the Go owner helper) with the existing budget, so a limited index covers every top-level folder to some depth instead of sinking into the first one. Zed makes the same trade (eager depth limit 5 outside git, rest on demand).
2. **Reword the limited note** to say what was searched and how to get full results (open a project folder).

Do lazy indexing (don't scan until the palette needs files) second. It saves background cost but does **not** change what the user sees, because the note already only shows for a non-empty query. Don't build streaming, Spotlight reuse, or repo-root selection now.

## Current behavior (confirmed in code)

| Question | Answer | Evidence |
|---|---|---|
| Root choice | cwd of the terminal pane in `context.lastTerminalLikePane` (`resolved.localCWD`). No repo-root logic. The same target feeds the file tree panel, so tree root and search root are one value. | `Ibudo/FileTree/FileTreeRuntimeStore.swift:710-740` |
| When the index is built | On every root reconcile, not on search. A saved snapshot is loaded first. A rebuild is enqueued if status is idle/queued/indexing/failed/unavailable/stale, or on return from an inactive root. `.ready` and `.limited` are not rebuilt. | `Ibudo/FileSearch/FileSearchRuntimeStore.swift:257-268`, `FileSearchSnapshotReconciler.swift:433-440`, reconcile driver `Ibudo/Runtime/FilesRuntimeCoordinator.swift:194-201` |
| Rebuild on changes | FSEvents watcher on the root path (recursive), every consumed tree event calls `markActiveRootStaleAndRebuild`. Next rebuild waits `max(1 s, 10 × last rebuild duration)`. A 5 s scan means at least ~50 s between rebuilds while the tab is displayed. Whether events are filtered before this call was not checked. | `Ibudo/RuntimeComposition/FilesRuntimeComposition.swift:176-183`, `IbudoServices/FileWatch/LocalFileWatchService.swift:208-226`, `FileSearchRuntimeStore.swift:523-571,693` |
| Limits | 200 query results, 50,000 records, depth 32, 5,000 ms. Reasons `recordCount`, `depth`, `elapsedTime`. | `IbudoCore/FileSearch/FileSearchPolicy.swift:39-42`, `FileSearchContracts.swift:75-79` |
| Scanner | Recursive depth-first over `opendir`/`readdir` order (unsorted). Records files **and directories** (palette shows only files). Recurses into `.package` (`.app`, `.xcodeproj`, …). Does not recurse into symlinks. Hitting the record cap stops the whole traversal. Hitting depth stops that directory's remaining children. | `IbudoServices/FileSearch/LocalFileSearchIndexService.swift:265-382,561-584` |
| Ignore rules | Skips dotfiles/dot-directories and a fixed name list (`.DS_Store .build .cache .git .next .svelte-kit .swiftpm build dist node_modules target vendor`). **No `.gitignore` handling** anywhere in the scanner. `~/Library` is not hidden and not in the list. | `LocalFileSearchIndexService.swift:301-307`, `IbudoCore/FileTree/FileTreePolicy.swift:170-183` |
| Status on limit | `.limited(summary)`. Treated as success: records are persisted and published, trace `file.search.index_limited`. | `FileSearchRebuildCoordinator.swift:244-245,407-419`, `LocalFileSearchIndexService.swift:223` |
| Persistence | 50k rows into SQLite `search_records` per rebuild unless the digest is unchanged. A code comment says rewriting an unchanged home-directory index held the shared DB queue (and the main thread's session write) for ~0.5 s. | `IbudoStorage/FileSearch/FileSearchIndexStore.swift:137-200` |
| Forwarded / remote | Local-root tabs of a forwarded workspace index **on the owner** via `files.search` + paged `files.page`. Budget is **10,000** records there (not 50k). The Go owner scanner re-implements the same rules (dotfiles + same noise list, depth, 10 s max, ≤50,000, depth ≤64) and is also depth-first. SSH panes use a different path (`SSHPaletteFileSource`), and `reconcileSelectedTab` returns `unavailable` for remote roots. | `Ibudo/RuntimeComposition/ForwardedFilesTree.swift:11,288-330`, `IbudoServices/Server/ServerFilesSearch.swift`, `TerminalServer/host_files.go:79-101`, `RemoteHelpers/ibudo-remote/internal/remotefs/local.go:108-200` |
| Forwarded timing | The forwarded index is already lazy: `index(for:)` runs from a palette search, not from reconcile. | `ForwardedFilesTree.swift:300-330`, `CommandRoutingLaunchBootstrap+PaletteSearch.swift:61-65` |
| Other consumers | The palette **and** the file tree panel's search box. Diagnostic actions rebuild/reset the index. I found no other consumer. | `FileTreePanelView.swift:154`, `IbudoCommands/FileSearch/FileSearchDiagnosticActionHandlers.swift` |

**Update 2026-12-04:** the "Ignore rules" row above is out of date: the local scanner now honours `.gitignore` files (`GitIgnoreStack`, `IbudoServices/FileSearch/LocalFileSearchIndexService.swift:277`), and it traverses breadth-first, not depth-first. The Go owner scanner was not rechecked.

### What the user sees

| State | Text | Where |
|---|---|---|
| `.limited`, palette query non-empty, and results empty or contain file rows | "Index limited in ~. Some files were not searched." (section "Files", note row; SSH variant "Index limited in \<root\>. Some files were not searched.") | `CommandRoutingLaunchBootstrap+PaletteSearch.swift:239-253`, `SSHPaletteFileSource.swift:87` |
| `.limited`, file tree panel search with no rows | "No results" / "Index limited"; status chip "Limited" | `IbudoAppShell/FileTree/FileTreePanelModels.swift:182-185,213-216` |
| `.failed(.failedIndexing)` | "Search failed" / "Indexing failed"; chip "Failed" | `FileTreePanelModels.swift:187-194,216-217,589-590` |
| Palette, index pending | Palette waits for the index (`isAwaitingIndex`: idle/queued/indexing); file rows are not shown until it completes | `PaletteSearch.swift:199-208,231-237` |

Nothing in the palette distinguishes "limited because the root is `~`" from "limited because this repo is big". `.failed(.failedIndexing)` is reachable only when the root `opendir` fails with a non-permission error or persistence throws (`LocalFileSearchIndexService.swift:384-402`, `FileSearchRebuildCoordinator.swift:284-297`). I found no code path that reports "too many files" as a failure.

### Not verified (need runtime)

- Which message the user saw (limited note vs "Indexing failed").
- What the 50k records contain. Depth-first + unsorted `readdir` suggests one or two large trees dominate (**Hypothesis**; `~/Library`, `~/Documents/<big project>`).
- Whether walking `~` triggers macOS privacy prompts for Documents/Desktop/Downloads (memory notes mention Documents re-prompts after rebuilds). **Hypothesis.**
- How often FSEvents under `~` trigger rebuilds on an idle machine.

Runtime capture to settle these (app already running in a terminal at `~`):
1. Open the palette in a `~` tab, type a query, screenshot the palette (exact text).
2. Read the trace/activity for `file.search.index_limited` or `index_failed`; capture `indexedCount`, `elapsedMilliseconds`, `limitReasons`, `maxDepthVisited` from `FileSearchIndexSummary`.
3. In the app DB, group `search_records` by first path component of the relative path (count per top-level folder) for the `~` root.
4. Count `file.search.index_queued` spans per minute with the tab idle but displayed.
5. Note any macOS folder-access prompt during step 1 (stop and tell the user, per standing rule).

## How other apps handle it

| Tool | Index or stream | Root / `~` behavior | User told? | Default excludes | Source |
|---|---|---|---|---|---|
| VS Code Quick Open | Stream: spawns ripgrep per query, no persistent index | Workspace folder. I found no doc on opening `~`; the closest evidence is reports that `search.exclude` doesn't always stop traversal | Not found | `node_modules` and `.gitignore`/`.ignore` honored (`search.useIgnoreFiles` true); exclude settings configurable | [Maintainer on ripgrep](https://github.com/microsoft/vscode/issues/203872), [docs](https://code.visualstudio.com/docs/editing/codebasics) |
| Zed file finder | Index: worktree scan | Outside git, scans eagerly to `file_scan_depth` (default 5), deeper directories on demand. Git roots scanned fully | Yes: status bar "Partial file index"; docs say unindexed contents are invisible to finder/search | `file_scan_exclusions` (`.git`, `.DS_Store`, …) | [Settings reference](https://zed.dev/docs/reference/all-settings); [large-tree issue](https://github.com/zed-industries/zed/issues/63749) (via search result, not opened) |
| JetBrains IDEs | Index (project analysis) | Project roots; user marks directories Excluded | I did not find a "too many files" message in the docs | Excluded folders, name patterns | [Indexing](https://www.jetbrains.com/help/idea/indexing.html) |
| Sublime Goto Anything | Per-project file list; separate symbol index | `index_exclude_patterns` affects the **symbol** index only; `file_exclude_patterns`/`folder_exclude_patterns` hide from Goto Anything | Not found | Settings-driven | [Projects](https://www.sublimetext.com/docs/projects.html), [settings (unofficial)](https://sublime-text-unofficial-documentation.readthedocs.io/en/latest/reference/settings.html) |
| fzf | Stream: walks cwd on start, no index | Walks under cwd; `--walker-skip` / `FZF_DEFAULT_COMMAND` to cut it down | No | None by default; README points to fd/`.gitignore`-aware tools | [fzf README](https://github.com/junegunn/fzf) |
| fd | Stream, parallel walk, no index | cwd. README benchmarks a home folder of ~4M files on warm cache | No | Hidden files and `.gitignore` ignored by default | [fd README](https://github.com/sharkdp/fd) |
| Telescope `find_files` | Stream via external command | cwd; ripgrep preferred, `fd` recommended | Not documented | Respects `.gitignore`; hidden-file default not documented | [Telescope README](https://github.com/nvim-telescope/telescope.nvim) |
| Raycast Search Files | **Own local index**, name-only by default; Spotlight only for optional Content Search | **Indexes the home folder by default** (plus `/Applications`); scopes configurable | Index status/settings UI; per-scope control | Hidden files, `.gitignore`/`.ignore`/`.rayignore`, `node_modules`, caches, tool cache dirs | [Raycast manual](https://manual.raycast.com/file-search) |
| Alfred | Not verified | Docs page does not say whether it uses Spotlight | n/a | n/a | [Alfred help](https://www.alfredapp.com/help/features/file-search/) |
| Spotlight / `NSMetadataQuery` | System index, live queries | User home scope exists in the API (**from general knowledge; Apple's page body did not load, so unverified**). Users exclude folders via Search Privacy; `.noindex` suffix excluded | System UI | Privacy list | [Apple: Search Privacy](https://support.apple.com/guide/mac-help/prevent-spotlight-searches-specific-folders-mchl1bb43b84/mac) |
| Warp `files:` / Cmd+O | Repo index; a user report says the file count equals `git ls-files --cached --others --exclude-standard` | Indexes git repos, not arbitrary directories (user report, not docs) | Not found | Git ignore rules | [Command palette docs](https://docs.warp.dev/terminal/command-palette/), [issue #16139](https://github.com/warpdotdev/warp/issues/16139) |

What the table says about our case:
- Streaming tools (VS Code, fzf, fd, Telescope) avoid the index problem by always paying the walk cost and by honoring `.gitignore`. None of the primary sources I read special-case `~`.
- The two tools that index a non-repo root (Zed, Raycast) both bound the work and tell the user: Zed with a depth limit and a "Partial file index" message, Raycast with ignore rules, scopes and a visible index.
- Warp avoids the problem by indexing git repos only.

## Options

### A. Don't index until the user searches files (or enters a Files scope)

Strongest version: a displayed `~` tab costs nothing until needed. No 5 s scan on every directory change, no 50k-row SQLite write, no FSEvents-driven rebuild loop, no folder-access prompts from a scan nobody asked for. The forwarded path already works this way, so local becomes consistent.

Cost, from our code:
- `FileSearchRuntimeStore.reconcileSelectedTab`: gate `enqueueRebuild(reason: "reconcile")` (`:257-268`) behind a "wanted" flag per tab. Add `requestIndex(tabID:)`.
- Callers of the trigger: palette open/first non-empty query (`CommandRoutingLaunchBootstrap+PaletteSearch.swift:199-208` already treats `.idle` as awaiting), the file tree panel search box, and the planned Files scope.
- `markActiveRootStaleAndRebuild` must skip tabs with no index (`:523-571`).
- Roughly 50-100 lines plus store tests. No scanner, storage, or protocol change.

Risks:
- First search after cd into a big root waits for the scan (up to 5 s). Today that wait is hidden behind background work.
- **Does not fix the user's report.** The note only appears for a non-empty query, which already implies the user is searching files.
- A persisted snapshot is still loaded on reconcile (`FileSearchRuntimeStore.swift:226-243`); decide whether lazy also skips that.

Verdict: good cost fix, second in order.

### B. Treat `~` and other huge roots differently

Three variants.

**B1. Skip (no index, explicit message).** Simple: a root-is-home (or `/`, `/Users`, `/Volumes`) check in `FileSearchPolicy`, a new `FileSearchUnavailableReason` (e.g. `rootTooLarge`) and its title/detail in `FileTreePanelModels` plus the palette note. Roughly 60 lines; touches the persisted raw-value codec (`FileSearchIndexRowCodec`) and diagnostics switches. Risk: a hard-coded list is wrong for home dirs that are a dotfiles repo or intentionally searched, and it removes search where Raycast users expect it. Also a dishonest "cannot" where the real situation is "partial".

**B2. Shallow-first index (recommended).** Change traversal order, not policy. A breadth-first queue with the same 50k/5 s budget means a limited index holds every top-level folder to some depth before any folder goes deep. Same idea as Zed's eager depth limit, but it degrades gracefully instead of stopping at a fixed depth.
- Swift: `LocalFileSearchIndexService.scanDirectory` (`:265-382`) becomes a queue loop; `ScanState` and the clock/budget checks stay.
- Go: `LocalSearch` in `RemoteHelpers/ibudo-remote/internal/remotefs/local.go:108-200` needs the same change. Both scanners must keep parity (owner indexes forwarded workspaces).
- Tests: existing scanner tests assume the current record order in places (**not checked**); new ordering tests in SwiftPM and Go.
- Roughly 40-60 lines per scanner plus tests.

Risks: record order changes for every root (ranking uses scores, so low risk, but any test or digest that depends on order breaks). The directory queue holds up to one entry per directory (bounded by the 50k cap). Does not by itself skip `~/Library`.

**B3. Ask.** A prompt per `~` tab ("index your home folder?") is another modal for a thing most users do not want. Rejected.

Optionally add a **home-root exclude list** (`Library`, `Applications`, `Movies`, `Music`, `Pictures`) applied only when the root is `~`. Cheap, but based on guesses until step 3 of the runtime capture says what fills the index.

### C. Stream results without an index (ripgrep/fd style)

Strongest version: no staleness, no storage, no limits other than the user's patience. VS Code, fzf, fd and Telescope all work this way, and a per-query walk with `.gitignore` handling is the best fit for a repo.

Cost, from our code: large.
- New walker service with cancellation and incremental results. The palette pipeline takes one completion per source (`CommandPaletteSearchSources.enrich`, `PaletteSearch.swift:317-323`), so partial results need a new publish path.
- Forwarded workspaces: owner `files.search` is a token + pages protocol (`host_files.go:79-120`, `ServerFilesSearch.swift`). Streaming needs a new protocol method on both sides, plus Go helper changes.
- Either bundle/shell out to `rg`/`fd` (not verified as available on user machines) or write `.gitignore` parsing in Swift and Go.
- Replaces the SQLite index, its stale-marking and watcher rebuild logic. Hundreds of lines across at least five modules.

Risks: every keystroke re-walks `~` unless results are cached, which is an index again. The reports above show even ripgrep-based search is slow in huge trees.

Verdict: not now. `.gitignore` support is worth its own ticket for repo roots regardless.

### D. Reuse Spotlight for home-directory searches

Strongest version: the system already indexed `~` for free, so there is no scan and no budget, and live updates come from the query. Raycast is a precedent for using Spotlight for content search only.

Cost: a new `NSMetadataQuery` adapter in `IbudoServices` plus a palette source; results need mapping to `FileSearchRecord`. Moderate (~150-250 lines), but only for macOS local roots.

Risks:
- **Viewer parity contract:** forwarded workspaces must work via the owner. A Linux owner has no Spotlight; a macOS owner needs a new protocol method. Local-only search would break parity.
- Results depend on the user's Spotlight Privacy list and indexer health. Raycast's manual says the OS index may be unhealthy or incomplete.
- Spotlight includes `~/Library` and every file type; ranking and "hidden/noise" semantics differ from `FileSearchPolicy`.
- Whether Spotlight avoids the folder-access prompts a walk would trigger is **unverified**.
- The Apple `NSMetadataQuery` page did not load, so scope and limit claims are from general knowledge.

Verdict: reject as the primary fix; revisit only if B2 is not good enough for `~`.

### E. Repo root instead of cwd inside a repo

Strongest version: searching the whole repo from a subdirectory is what people expect, and Warp indexes repos only.

Cost: root choice is shared with the file tree panel (`FileTreeRuntimeStore.target(from:)`), so search needs its own root, or the tree root changes too (a behavior change). Git context lives in `GitFocusedRepoRuntimeStore`; search would need a dependency on it. Moderate, with cross-feature coupling.

Risks: wrong for a dotfiles repo with `~` as the work tree (repo root is the huge root). Big monorepos then hit the same limit. Does nothing for `~` when it is not a repo.

Verdict: separate feature, not the fix for this ticket.

### F. Better messaging when limited

Strongest version: a limited index is a normal condition for big roots, so the UI should say what happened and what to do, with no failure framing. Zed's "Partial file index" is the model.

Cost: small. Note text at `PaletteSearch.swift:239-253` and `SSHPaletteFileSource.swift:87`; panel strings at `FileTreePanelModels.swift:184,215`. Roughly 15 lines plus the existing note tests (`RuntimeLaunchBootstrapTests+CommandPaletteRelease.swift:90`, `SSHRemoteCWDCompositionBindingTests.swift:211`). Example: "Searched the first 50,000 items in ~. Open a project folder for full results."

Risks: the message must stay true for the forwarded 10k budget (use `summary.indexedCount`, not a constant). Messaging alone leaves search in `~` poor.

## Recommendation

One plan, in this order:

1. **Confirm the message and the contents** (runtime capture above). 20 minutes, decides whether B2 needs a home-root exclude list.
2. **Build B2 + F together:** shallow-first scan in the Swift and Go scanners, and a limited note that states the count and what to do. This is the smallest change that makes a limited index in `~` useful and makes the message read as information.
3. **Then A** (lazy indexing), tied to the Files scope work: the scope's open action is the natural trigger, and the same trigger serves the palette query and the panel search.
4. **Park** C (separate `.gitignore` ticket), D, E.

First thing I would build: B2 in the Swift scanner with a test that a root with two large subtrees contains shallow files from both when the cap is hit. Then the Go scanner with the same test, then the note.

## Open questions for the user

1. What exact text did you see: "Index limited in ~…" (limited) or "Indexing failed" (failure)? A screenshot of the palette and the file tree panel would settle it.
2. Do you ever want to find files from `~` by name, or is the goal only that nothing looks broken there?
3. Is it acceptable that results in a limited root are the shallow slice (e.g. `~/projects/x/README.md` found, a file nine levels down not)?
4. Should `.gitignore` be honored in search (separate ticket), given it is the main difference from VS Code, fd and Telescope?
5. For forwarded workspaces, is the 10,000-record budget deliberate (`ForwardedFilesTree.swift:11`)? It makes `~` on an owner hit the limit at a fifth of the local size.
