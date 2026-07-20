# Ibudo git-changes.04 Completion

Date: 2026-07-20

Task: `git-changes.04` Reusable Diff Renderer Host

Design: `docs/specs/2026-07-18-ibudo-git-changes-04-design.md`

Plan: `docs/plans/2026-07-18-ibudo-git-changes-04.md`

## Scope Completed

- Added reusable diff document, bridge, acknowledgement, event-validation,
  restore-hint, and module-boundary contracts in `IbudoCore`.
- Added `IbudoWebAssets` ownership for a deterministic bundled SvelteKit
  renderer, asset manifest, production dependency evidence, third-party
  notices, and committed build output.
- Added the vanilla `@pierre/diffs` `CodeView` renderer with pinned production
  dependencies, collapsed initial files, bounded highlighting workers,
  structured file and hunk rendering, selection and focus intents, progress,
  readable fallbacks, and empty-document completion.
- Added `IbudoDiffRuntime` ownership for the bundle-only WebKit shell, custom
  scheme handler, navigation and message policy, typed bridge transport,
  diagnostics, renderer handles, and pane-keyed runtime store.
- Added automatic bounded document delivery through ordered acknowledged
  batches, file fragmentation, generation supersession, hard document and file
  limits, bounded normalization, cancellation, and renderer completion or
  failure propagation.
- Added native Changes-pane hosting and runtime composition keyed by stable pane
  content identity. Captured pane context remains authoritative while transient
  renderer restore hints are validated and persisted separately.
- Added lifecycle handling for pane removal, app termination, renderer process
  recovery, stale intent cancellation, non-cooperative consumer teardown, and
  complete WebView, worker, handler, and task release.
- Added deterministic frontend recipes for install, check, test, build, format,
  synchronization, and bundle verification. `mise.toml` remains the sole
  Node/pnpm version authority.

## Catalog Exit Criteria

- **Diff renderer loads from bundled app resources:** production and debug app
  bundles were built and verified against the source manifest. Each verified
  bundle contained 364 allowlisted resources and one worker.
- **Renderer receives structured diff payloads:** pure contract, runtime, web,
  and real-WKWebView tests cover typed documents, ordered structured batches,
  fragmented files, acknowledgements, events, and supersession.
- **Large diff loading has visible progress or bounded fallback:** the renderer
  reports bounded delivery and highlighting progress, preserves readable worker
  and unrenderable fallbacks, and enforces transport, file, allocation, and
  retained-state limits.
- **Renderer lifecycle is owned by native pane host:** pane-keyed runtime tests
  cover creation, retained hosting, captured Changes context, recovery,
  cancellation, removal, termination, and deallocation.

## Boundary Held

- No live Git diff acquisition, selected-file orchestration, file or hunk
  staging, stale patch validation, or complete Changes-pane workflow. Those
  remain `git-changes.05`.
- No sidebar mini-diff, commit or stash data acquisition, branch workflow,
  stash workflow, GitHub or PR workflow, watcher refresh, or remote Git.
- No repository or filesystem access from the web renderer. Native code remains
  authoritative for Git state, pane identity, lifecycle, safety, and diagnostics.
- No external navigation, external subresources, subframe bridge messages, or
  arbitrary custom-scheme paths are accepted by the renderer host.
- Manual visual and interaction acceptance remains user-owned. This document
  records automated runtime, bundle, build, and review evidence only.

## Evidence Map

- Design: `docs/specs/2026-07-18-ibudo-git-changes-04-design.md`.
- Plan: `docs/plans/2026-07-18-ibudo-git-changes-04.md`.
- Core contracts: `IbudoCore/Diff/`.
- Asset catalog and manifest: `IbudoWebAssets/DiffRendererAssetCatalog.swift`
  and `IbudoWebAssets/DiffRendererAssetManifest.swift`.
- Web renderer source and deterministic bundle tooling:
  `IbudoWebAssets/DiffRenderer/web/`.
- Native WebKit runtime and bridge: `IbudoDiffRuntime/`.
- App composition and lifecycle: `Ibudo/Runtime/DiffRuntimeCoordinator.swift`,
  `Ibudo/Runtime/DiffRuntimeTerminationSequence.swift`, and
  `Ibudo/RuntimeComposition/DiffRuntimeComposition.swift`.
- App-shell host: `IbudoAppShell/Git/DiffRendererNativeHost.swift` and
  `IbudoAppShell/AppChrome/PaneContentRenderer.swift`.
- Pure automated coverage:
  `SwiftPMTests/IbudoCoreSwiftPMTests/`,
  `SwiftPMTests/IbudoWebAssetsSwiftPMTests/`, and
  `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/`.
- Hosted automated coverage: `IbudoTests/DiffRendererBundleWebKitTests.swift`,
  `IbudoTests/DiffRendererBridgeWebKitTests.swift`,
  `IbudoTests/DiffRendererNativeHostTests.swift`,
  `IbudoTests/RuntimeLaunchBootstrapDiffRendererTests.swift`, and
  `IbudoTests/DiffRendererHostedAppTests.swift`.
- Feature commit: `3994a7cd feat(git): add reusable diff renderer`.
- Merge commit: `f662a8dd feat(git): merge git changes 04`.

## Final Review Evidence

The complete implementation received five blocker-focused blind review passes
against the catalog, design, and plan. Each pass used five independent
reviewers. Confirmed findings were reconciled against source and tests before
correction.

The review and diagnosis loop corrected issues in these areas:

- normal-build asset ownership and exact app-bundle verification;
- production unavailable and readable worker-fallback states;
- whole-file fragmentation, hard delivery bounds, and incremental `CodeView`
  reuse;
- opaque bridge identity, per-file classification, structured WebKit arguments,
  and semantic fragment metadata validation;
- Svelte/Pierre source indexing, renderer-ready and render-complete handshakes,
  and empty-document completion;
- captured Changes context, transient restore hints, rejected-event diagnostics,
  current renderer failure propagation, and stale intent cancellation;
- bounded allocation, non-cooperative consumer teardown, and complete runtime
  deallocation;
- repository-wide SwiftLint `file_length` compliance.

Pass five found four confirmed blockers. One consolidated correction fixed
worker-fallback visibility, empty-document completion, bounded intent teardown,
and bridge file length. Per the review policy, no sixth pass was added.

## Recorded Verification

Frontend renderer checks:

```sh
just diff-renderer-check
just diff-renderer-test
just diff-renderer-build
just diff-renderer-verify
```

Result: passed. The final renderer suite ran 102 tests. Svelte type checking,
ESLint, formatting, deterministic asset policy, production dependency evidence,
manifest verification, and bundle verification passed.

SwiftPM suite:

```sh
just swiftpm-test
```

Result: passed with 1,715 tests across 165 suites before the feature commit. The
merged `main` verification later passed with 1,810 tests after incorporating
concurrent SSH work.

Focused real-WebKit component coverage:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBridgeWebKitTests
```

Result: passed with 5 XCTest tests. The suite covers bundled renderer loading,
structured acknowledged delivery, normal and fragmented documents, generation
supersession, renderer completion, worker fallback, fatal failure propagation,
typed intents, and release behavior.

App builds and bundle verification:

```sh
just build
just build-debug-app
just diff-renderer-verify-app-bundles
```

Result: passed for production and debug app bundles. Each bundle matched the
source manifest with 364 resources and one worker.

File-length policy:

```sh
swiftlint lint --no-cache --only-rule file_length
```

Result: passed with zero errors. Existing warning-level findings remained
accepted by repository policy.

Formatting and whitespace checks:

```sh
just format
just diff-renderer-format
git diff --check
```

Result: passed for source and documentation changes. Generated renderer output
remained byte-for-byte manifest verified.

## Known Unrelated Verification Failures

The full Xcode suites were not completely green during final review. Recorded
failures were outside the diff-renderer implementation: existing workspace-tab
component assertions and a command-routing crash, one hosted SSH privacy
integration failure, and one environment-sensitive SSH locale assertion for
`SendEnv=LC_CTYPE`. After the feature was merged with concurrent SSH credential
work, the combined component target also exposed existing SSH test-visibility
compile errors. These were kept outside `git-changes.04`; the focused WebKit
suite, SwiftPM suite, app builds, and bundle verification remained green.

## Tracker Scope

Only `git-changes.04` is newly complete. `git-changes.05`, `git-changes.06`,
`git-changes.07`, `git-changes.08`, `git-changes.09`, and later Git tasks remain
open. Live repository diff acquisition, complete Changes-pane behavior, staging
from diffs, watcher coordination, branch and stash workflows, GitHub and PR
flows, remote Git, and large-repository workflow hardening remain downstream.
