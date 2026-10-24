# Testing Strategy

Status: agreed.

- Ibudo uses a contract-first testing strategy.
- Each major subsystem gets behavioral contracts before implementation details settle.
- Tests assert each contract at the cheapest reliable layer.
- Native runtime acceptance tests cover behavior that code-only tests cannot prove.
- Terminal lifecycle gets the first and strictest runtime harness.
- UI tests stay thin and evidence-driven.
- Screenshots are diagnostic artifacts unless visual rendering is the behavior under test.

Primary contracts:

| Contract | Owns |
| --- | --- |
| Terminal lifecycle | Pane terminal identity, surface lifecycle, cwd/title/focus metadata, process exit, restore intent. |
| Pane/app state | Workspace tabs, pane content identity, focus, sidebar context, persistence boundaries. |
| Git | Repo discovery, status, staging, hunk actions, destructive actions, refresh, activity records. |
| File tree and preview | Root follow/capture, lazy loading, filtering, path safety, preview limits, remote degradation. |
| Config | TOML source of truth, Ghostty import, hot reload, validation, effective appearance. |
| Persistence and restore | SQLite records, runtime-only exclusions, fresh terminal restore, resettable session state. |
| Native UI runtime | First render, focus routing, key routing, split movement, stale async result handling. |

Test layers:

| Layer | Purpose |
| --- | --- |
| Unit | Pure models, reducers, parsers, policy, validation, stale-result decisions. |
| Integration | Real temp Git repos, temp directories, TOML files, SQLite stores, service queues. |
| Native runtime acceptance | Launched app plus test-gated debug surface for terminal, pane, config, and activity facts. |
| UI smoke/regression | Small black-box flows for app launch, terminal rendering, focus, splits, restore, and key routing. |

Terminal lifecycle tests:

| Layer | Coverage |
| --- | --- |
| Unit | `requested_cwd`, `reported_cwd`, `effective_cwd`; title precedence; focus propagation; last-pane exit policy; restore metadata; key routing policy. |
| Integration | Lifecycle manager create/show/hide/move/close/destroy by pane content id; view churn does not destroy shell process; process exit closes pane once; close confirmation uses Ghostty/libghostty signal. |
| Runtime acceptance | Initial terminal is interactive; typed text renders before Enter; input routes to the visible focused terminal after split/move/close churn; hidden pane keeps process alive; closed pane releases runtime and cannot be re-adopted; restore starts fresh from saved `effective_cwd`. |

Git tests:

| Layer | Coverage |
| --- | --- |
| Unit | Porcelain and NUL-delimited parsing, rename and binary diff parsing, branch/upstream parsing, `gh` JSON/error classification, destructive action availability and wording. |
| Integration | Stage/unstage file and hunk, discard tracked file, trash untracked file, commit exactly staged content, stash flows, branch flows, watcher/index refresh coalescing, stale diff rejection. |
| Runtime acceptance | Git panel follows focused local terminal repo; Changes pane captures repo root and does not retarget; SSH Git shows unavailable day one; Activity Log records Git operation results with repo scope. |

Git behavior tests use real temporary repositories. Mocked output is only for parser and error-boundary tests.

File tree and preview tests:

| Layer | Coverage |
| --- | --- |
| Unit | Navigation, filtering, selection preservation, path formatting, create/rename validation, preview type decisions, read-limit policy. |
| Integration | Lazy directory loading, create/rename/delete service behavior, path traversal and symlink escape rejection, large preview caps, binary detection, Git badge sourcing, remote helper degraded state. |
| Runtime acceptance | File tree panel follows focused terminal/SSH cwd; manual root changes pause auto-follow; file preview pane captures path and does not retarget; failed operations surface inline and in Activity Log. |

Watcher tests are serialized and isolated from the fast unit suite.

Config, persistence, and restore tests:

| Layer | Coverage |
| --- | --- |
| Unit | TOML parse/defaults/validation, Ghostty import, Ibudo-owned opacity and blur, invalid config fallback, keymap conflicts, diagnostics redaction and truncation. |
| Integration | Settings model writes TOML, external TOML hot reload, external Ghostty config reload, SQLite workspace persistence, runtime-only exclusion, Activity Log retention, diagnostics export bounds. |
| Runtime acceptance | Opacity/blur apply live; config parse errors appear in settings and Activity Log; relaunch restores tabs, split layout, pane records, captured Git/file context, and fresh terminal sessions. |

Ibudo TOML is the settings source of truth. UserDefaults is not a hidden settings store.

Test-gated debug surface:

| Fact | Use |
| --- | --- |
| Focused pane id | Verify app focus and command routing. |
| Last terminal-like pane id | Verify cwd-dependent panels and composer target. |
| Pane runtime states | Verify lifecycle create/hide/show/move/close/destroy. |
| Terminal text | Verify input/render behavior without screenshot scraping. |
| First responder/focus state | Verify native focus routing. |
| Cwd/title metadata | Verify shell integration and fallback behavior. |
| Render/present counts | Verify visible terminal updates. |
| Activity Log entries | Verify user-visible operation records. |
| Config state | Verify hot reload and effective appearance. |

The debug surface is available only in debug/test builds or behind an explicit launch flag. It returns structured JSON.

CI grouping:

| Group | Scope |
| --- | --- |
| Fast | Unit tests on every change. |
| Integration | Temp repo, temp directory, config, SQLite, and service tests on PR/pre-merge. |
| Native runtime | Serialized macOS lane for launched-app runtime acceptance. |
| Slow/isolated | Watcher, relaunch, rendering, and timing-sensitive regressions with explicit timeouts. |

Local verification:

- `just check` reports Swift formatting diagnostics and runs SwiftLint without rewriting files. Both format recipes cover all first-party Swift roots. Formatter warnings remain advisory; SwiftLint error thresholds remain enforced.
- `just format` applies formatting corrections. `just format-check` checks the same first-party Swift sources without modifying them.
- During development, use `swift test --filter <suite>` or `just focused-test <scheme> <selector>` for the changed contract. Keep Xcode tests serial with coverage disabled and shared DerivedData.
- `just verify` runs the read-only checks, SwiftPM, Xcode unit/component/integration, remote-helper vet/tests/source freshness, and installer tests once each. It does not also run the aggregate `just test` recipe.
- Changes rendering is native. Its session and view behavior use the component and hosted suites; syntax highlighting is covered by SwiftPM. `just native-syntax-test` checks the standalone highlighting asset engine, and `just native-syntax-build` regenerates its bundled assets.
- `just remote-helper-verify-fresh` rebuilds each helper once with the exact toolchain declared in its `go.mod` and compares against the committed bundle without rewriting it. `just remote-helper-sync` refreshes stale helpers and retains the two-build determinism check.
- `just verify-packaging` checks helper source freshness, builds both app variants, and compares their embedded helper resources with the verified shipping bundles. App identities, entitlements, and storage namespaces remain separate.
- `just copy-app` verifies helper source freshness and the built app helper resources before staging and replacing the installed app. If a helper resource check fails, run `just remote-helper-sync`, then retry. Failed copying or replacement preserves the installed app. `just install-app-test` exercises installation success and failure using disposable directories.
- `just environment-test` and the explicit SSH, watcher, signed-Keychain, and SQLite inspection recipes remain separate acceptance checks for changes involving those environments. `just verify` does not claim to run opt-in acceptance flows.
- Each test belongs to one routine target unless different compilation modes prove distinct contracts. Tests constructing window-hosted views belong in the app-hosted integration tier.

Reference lessons:

- Muxy uses many focused Swift model/service tests for terminal sessions, Git parsing, file tree state, and settings.
- cmux uses black-box runtime probes for terminal interactivity, focus routing, config sync, split behavior, and relaunch behavior.
- Warp separates model tests for config, workspace persistence, Git refresh gates, and terminal behavior.
- T3code keeps contract tests, runtime-state tests, browser tests, integration harnesses, and desktop smoke tests separate.
- Zed uses grouped native test execution and explicit slow-test handling.
