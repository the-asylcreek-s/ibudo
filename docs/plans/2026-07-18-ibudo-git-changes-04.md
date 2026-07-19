# Ibudo Git Changes 04 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Build a reusable native-owned diff renderer host that loads a committed Svelte/Pierre bundle, receives bounded structured diff documents, presents progress and safe fallbacks, and survives pane lifecycle churn without adding the live Changes workflow.

**Architecture:** Add source-neutral diff and bridge contracts to `IbudoCore`, promote `IbudoWebAssets` for the renderer source and committed bundle, and add `IbudoDiffRuntime` for WebKit, bridge, lifecycle, and diagnostics ownership. `Ibudo` composes fixture/provider and intent seams, while `IbudoAppShell` remains a passive NSView host with a dedicated Changes renderer closure.

**Tech Stack:** Swift 6, AppKit, WebKit, SwiftUI, Swift Package Manager, XcodeGen, SvelteKit, TypeScript, Vite, Vitest, Tailwind CSS, adapter-static, ESLint, Prettier, pnpm through mise, `@pierre/diffs` 1.2.12, Xcode component/integration tests.

**Source Spec:** `docs/specs/2026-07-18-ibudo-git-changes-04-design.md`

---

## Repo Reconciliation

- Verified: the current catalog makes `git-changes.04` the reusable bundled renderer host and `git-changes.05` the live Changes pane. Older Git architecture task numbering does not override this boundary.
- Verified: the completion tracker marks `architecture-contracts.01`, `architecture-contracts.04`, `file-preview.02`, `git-changes.01`, `git-changes.02`, and `git-changes.03` complete; `.04` is not started.
- Verified: `ChangesPaneContext` and `ChangesPaneRendererRestoreState` already live in `IbudoCore/Git/GitFocusedRepoContracts.swift`; `.04` must preserve captured repo identity and best-effort restore hints without persisting payloads or WebKit state.
- Verified: `GitRuntimeCoordinator` and `git.open_changes` already create and focus captured Changes panes. `.04` does not reopen repo resolution, retargeting, or pane-creation rules.
- Verified: `PaneContentRenderer` has dedicated terminal, file-preview, and browser closures, but `.changes` still falls through to the placeholder renderer.
- Verified: `BonsplitWorkspaceTabSurface` uses `.keepAllAlive`, keys render requests by `PaneContentID`, and distinguishes keyboard focus. These are the host seams for reuse across tab switches and pane moves.
- Verified: pane-close and workspace/tab reconciliation already release or reconcile browser runtimes from `IbudoApp`, `CommandRoutingLaunchBootstrap+Registry`, and workspace runtime callbacks. Diff runtime cleanup must join those same lifecycle paths.
- Verified: `IbudoBrowserRuntime` provides useful factory, handle, store, weak-observer, focus, and reconciliation patterns, but its profiles, arbitrary navigation, website storage, and metadata rules are not reusable diff-renderer policy.
- Verified: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift` documents `IbudoWebAssets` as future work but has no `IbudoDiffRuntime` boundary. Both targets and their dependency rules must become explicit.
- Verified: `Package.swift` owns directory-based SwiftPM target/test membership; `project.yml` owns Xcode targets, app/test dependencies, resources, and schemes.
- Verified: the app targets currently copy `Assets.xcassets`, shell integration, and tool integrations directly. There is no existing cross-Xcode/SwiftPM bundled-web-resource locator.
- Verified: `mise.toml` pins Node 24.16.0 and pnpm 11.1.2. Frontend recipes must use those pins through `mise exec --`.
- Verified: `justfile` centralizes the shared DerivedData path and serial Xcode test flags. New Xcode verification must route through its recipes.
- Verified: the approved spec requires three real-WKWebView proofs before broad app integration: complete bundle/worker loading, bounded acknowledged delivery with cancellation, and normal/large selection-copy-find behavior.
- Reconciled resource shape: scaffold the web project under `IbudoWebAssets/DiffRenderer/web/` and let `sv create` determine its project files and source layout. Configure adapter-static to emit the committed production bundle under `IbudoWebAssets/DiffRenderer/web/build/`. SwiftPM exposes `web/build/` through `Bundle.module`; Xcode app targets copy that output under `Contents/Resources/DiffRenderer`, and the asset catalog accepts an injected bundle so both build systems use one manifest contract.
- Reconciled production data boundary: `.04` adds an injected `DiffDocumentProviding` seam. Tests and hosted proof builds inject deterministic fixtures; the ordinary app default supplies an explicit unavailable/empty document state and never runs Git. `.05` will replace that provider with live repo acquisition.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Run every Swift, SwiftPM, XcodeGen, Xcode, SwiftLint, SwiftFormat, and wrapping `just` command outside the sandbox.
- Put pure contract tests under `SwiftPMTests/IbudoCoreSwiftPMTests/` and injected diff-runtime tests under `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/`.
- Treat a successful focused test command that runs zero tests as failed evidence.
- Run Xcode checks through `just focused-test`, `just component-test`, `just integration-test`, `just build-debug-app`, or the existing shared-DerivedData recipes. Keep `-enableCodeCoverage NO` and serial test execution.
- Run `just generate` after changing `project.yml` or target/resource membership.
- Every frontend command and recipe must invoke pnpm, pnpx, or Node through `mise exec --`. Do not invoke bare `pnpm`, `pnpx`, or `node`.
- `diff-renderer-format` is an intentional mutating command. Automated verification runs `diff-renderer-check` and does not rewrite files.
- Normal Swift/Xcode builds consume committed web resources. They must not install frontend dependencies or rebuild the renderer.
- Use `mktemp -d` plus cleanup traps for disposable renderer comparison/build output. Do not leave large artifacts under `/private/tmp`.
- Before completion of Swift changes, run `swiftlint lint --no-cache --only-rule file_length` repository-wide and accept no error-level findings.
- Manual visual, keyboard, focus, scrolling, selection, and interaction acceptance remains user-owned and must not be reported as automated success.

## Initial Budget Defaults And Spike Gate

These are conservative starting defaults to validate on the shipping macOS WKWebView runtime. They become the `.04` defaults only if Tasks 3 and 4 prove them without visible main-thread starvation. If a value fails, stop before app integration, record the measured failure, and replan the affected value rather than silently widening limits.

| Budget | Starting default |
| --- | ---: |
| Encoded bridge batch | 262,144 bytes |
| Items per bridge batch | 128 |
| Normal document source text | 1,048,576 bytes |
| Normal document files | 100 |
| Normal document lines | 20,000 |
| Normal maximum line | 16,384 bytes |
| Hard delivered-document cap | 8,388,608 bytes |
| Hard file cap | 500 |
| Hard line cap | 100,000 |
| Hard single-line cap | 65,536 bytes |
| Highlight work per document | 524,288 source bytes |
| Bounded raw-patch fallback | 262,144 bytes |
| Pierre worker pool | 2 workers |
| Highlight AST/result cache | 32 entries |

Generated/vendor files start collapsed whenever their typed file flag is set. Deletion-heavy files start collapsed at 1,000 deleted lines and an 80% deletion ratio. These presentation thresholds are injectable and are not user preferences in `.04`.

## File / Ownership Map

- Create: `IbudoCore/Diff/DiffDocumentContracts.swift`
  Owns source-neutral documents, files, hunks, lines, fallbacks, size classifications, summaries, policies, and capabilities.
- Create: `IbudoCore/Diff/DiffRendererBridgeContracts.swift`
  Owns protocol versions, request/event envelopes, operations, typed intents, progress, restore hints, failures, and validation outcomes.
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
  Promotes `IbudoWebAssets`, adds `IbudoDiffRuntime`, and records the accepted dependency direction.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/DiffDocumentContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/DiffRendererBridgeContractSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCoreSwiftPMTests/ModuleBoundaryDescriptorSwiftPMTests.swift`

- Create: `IbudoWebAssets/DiffRenderer/web/`
  Owns the scaffolded SvelteKit project, renderer source, Pierre adapter, normalized source index, bridge endpoint, worker pool, schema validation, fixtures, web tests, verification scripts, and committed adapter-static output. The scaffold determines its generated project files and source layout.
- Create: `IbudoWebAssets/DiffRendererAssetManifest.swift`
- Create: `IbudoWebAssets/DiffRendererAssetCatalog.swift`
  Owns native manifest decoding, bundle lookup, identity/hash validation, MIME metadata, and SwiftPM/Xcode bundle resolution.
- Test: `SwiftPMTests/IbudoWebAssetsSwiftPMTests/`
  Proves manifest/resource integrity without WebKit.

- Create: `IbudoDiffRuntime/DiffRendererSchemeHandler.swift`
  Owns the `ibudo-diff://bundle/` allowlist and manifest-declared response serving.
- Create: `IbudoDiffRuntime/DiffRendererWebView.swift`
  Owns WebKit configuration, main-frame/navigation policy, script handler installation, structured JavaScript calls, focus authorization, and content-process callbacks.
- Create: `IbudoDiffRuntime/DiffRendererBridge.swift`
  Owns readiness negotiation, bounded sequencing, acknowledgements, stale cancellation, event validation, and intent forwarding.
- Create: `IbudoDiffRuntime/DiffRendererRuntimeHandle.swift`
  Owns one pane's host view, current request/generation, visibility, focus, recovery, retry, degraded state, and teardown.
- Create: `IbudoDiffRuntime/DiffRendererRuntimeStore.swift`
  Owns pane-keyed lazy creation, reuse, release, and reconciliation.
- Create: `IbudoDiffRuntime/DiffRendererDiagnostics.swift`
  Owns typed trace/activity-safe events and redacted attributes.
- Test: `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/`
  Proves injected bridge, policy, lifecycle, recovery, cleanup, and diagnostics behavior.

- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
  Adds a dedicated Changes renderer closure and placeholder default.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
  Routes `.changes` only through that closure.
- Create: `IbudoAppShell/Git/DiffRendererNativeHost.swift`
  Passively hosts a runtime-owned NSView and relays pane-focus intent without importing WebKit or `IbudoDiffRuntime`.
- Modify/Test: `IbudoTests/PaneContentRendererTests.swift`
  Proves dedicated routing and placeholder behavior.

- Create: `Ibudo/RuntimeComposition/DiffRuntimeComposition.swift`
  Builds asset, runtime, diagnostics, document-provider, and intent-consumer dependencies.
- Create: `Ibudo/Runtime/DiffRuntimeCoordinator.swift`
  Adapts Changes render requests, pane focus, retry, restore-hint persistence, lifecycle reconciliation, and activity events.
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift`
  Adds injectable diff factories/provider/consumer/budgets for tests without adding Git acquisition.
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
- Modify: `Ibudo/Runtime/WorkspacePaneRuntimeCoordinator.swift`
  Wires the runtime, dedicated renderer, pane focus, close, tab/workspace reconciliation, and restore-hint updates.
- Test: `IbudoTests/DiffRendererBundleWebKitTests.swift`
- Test: `IbudoTests/DiffRendererBridgeWebKitTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapDiffRendererTests.swift`
- Test: `IbudoTests/DiffRendererHostedAppTests.swift`
  Separates real-WebKit, app-composition, and hosted lifecycle evidence along existing component/integration boundaries.

- Modify: `Package.swift`
  Adds `IbudoWebAssets`, `IbudoDiffRuntime`, and their SwiftPM test targets/resources.
- Modify: `project.yml`
  Adds library/test dependencies and copies the same committed renderer resources into both app configurations.
- Modify: `justfile`
  Adds explicit install/update, check, format, test, build, and verify recipes for the renderer.

Names in this map are preferred ownership shapes. Adapt a filename only when the current repository requires a more cohesive split; do not move responsibilities across the specified module boundaries.

## Explicit Non-Goals

- Do not run Git, parse live patch output, refresh repo caches, or watch repositories.
- Do not add the complete Changes pane file rail, toolbar, source/mode selector, selected-file orchestration, or unavailable-repo recovery flow.
- Do not stage, unstage, discard, apply patches, validate live stale hunks, or add line-level staging.
- Do not add commit, history, stash, branch/range, PR, remote, or GitHub diff acquisition.
- Do not create composer chips, review comments, or persistent selection/comment storage.
- Do not make JavaScript authoritative for Git state, pane identity, actions, confirmation, persistence, or diagnostics truth.
- Do not reuse browser profiles, arbitrary URL navigation, persistent website data, or browser storage APIs.
- Do not expose repository files, user-directory files, network APIs, clipboard APIs, command APIs, or general local-control APIs to JavaScript.
- Do not add an app-local HTTP server, general embedded-web framework, automatic Xcode-time dependency installation, or renderer build phase.
- Do not expose split diff mode in `.04`; keep it as a versioned future option only.
- Do not perform shipping-scale threshold tuning assigned to `hardening.02`.

## Task 1: Native Contracts And Module Targets

**Goal:** Pure, versioned diff contracts exist below UI/runtime code, and the repository recognizes `IbudoWebAssets` and `IbudoDiffRuntime` as real dependency boundaries.

**Files / Ownership:**

- Create: `IbudoCore/Diff/DiffDocumentContracts.swift`
- Create: `IbudoCore/Diff/DiffRendererBridgeContracts.swift`
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/DiffDocumentContractSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/DiffRendererBridgeContractSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoCoreSwiftPMTests/ModuleBoundaryDescriptorSwiftPMTests.swift`
- Modify: `Package.swift`
- Modify: `project.yml`
- Create: minimal compiling source roots under `IbudoWebAssets/` and `IbudoDiffRuntime/`

**Contract Delta:**

- Add `DiffDocument`, `DiffFile`, `DiffHunk`, `DiffLine`, summaries, ranges, stats, file status, line kind, size class/reasons, `DiffFallback`, `DiffRenderPolicy`, and `DiffRendererCapabilities` as `Sendable`, `Codable`, and `Equatable` value types where applicable.
- Keep identifiers stable and source-neutral. Pierre component names, worker types, DOM identities, Git commands, patch commands, and absolute paths are not part of these contracts.
- Add independently versioned request and renderer-event envelopes. Request envelopes carry protocol, request, pane, document, generation, and sequence identity, and acknowledgements carry the matching sequence identity. Renderer-event envelopes carry protocol, request, pane, document, generation, and event identity; they do not have a general sequence field.
- Model request operations and renderer events exactly within the approved spec. Unknown operations/events decode to rejection rather than gaining implicit behavior.
- Add typed intents for navigation, copy, hunk stage/unstage/discard, and comment-chip requests. Default capabilities disable every action intent.
- Add progress phases, degraded/failure codes, restore hints, selection/focused-target anchors, acknowledgements, and validation outcomes.
- Add source-neutral `DiffDocumentProviding` plus generation-safe continuation request/result contracts under `IbudoCore`. The interface supplies injected structured documents and continuations without importing app composition, Git services, WebKit, or repository acquisition.
- Validation rejects incompatible versions, malformed identity, stale request/generation, mismatched acknowledgements, unknown events, and subframe events before intent forwarding.
- Promote `IbudoWebAssets` from future to current modules and add `IbudoDiffRuntime` with dependencies only on `IbudoCore`, `IbudoDiagnostics`, `IbudoWebAssets`, AppKit, and WebKit.
- Keep `IbudoCore` free of AppKit, SwiftUI, WebKit, renderer dependencies, and process/filesystem behavior.
- Add real target/test membership without making the app depend on incomplete runtime behavior yet.

**Required Evidence:**

- Add focused tests first; the new selectors must initially fail because the contracts and targets do not exist.
- After implementation, run preferred selectors, adapting only to the final suite names and confirming nonzero test counts:

```sh
swift test --filter IbudoCoreSwiftPMTests.DiffDocumentContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.DiffRendererBridgeContractSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests.ModuleBoundariesSwiftPMTests
just generate
```

- Tests prove Codable round trips, stable IDs, source-neutral document-provider and continuation shapes, generation identity, capability defaults, budget boundary classification, fallback truncation metadata, protocol validation, stale/malformed/subframe rejection, and module dependency direction.
- `xcodegen` must produce both new library targets without adding web installation/build phases.

**Implementation Guidance:**

- Split the two core files further only along cohesive document versus bridge/failure ownership if `file_length` requires it.
- Prefer enum raw values that remain stable across the Swift/TypeScript schema boundary.
- Make budget values injectable; place accepted defaults in one native policy value after the spike gate.

**Allowed Freedom:**

- Summary/stat subtypes and validation helpers may be separate files.
- The exact numeric protocol version may start at `1`; it must not reuse the app version.

**Do Not Change:**

- Do not modify `ChangesPaneContext` capture or retargeting semantics.
- Do not add Git services, renderer UI, WebKit behavior, actions, or persistence in this task.

**Replan If:**

- A bridge value cannot be represented identically in Swift Codable and TypeScript JSON without custom lossy conversion. Stop and narrow the schema before either runtime depends on it.
- Adding the targets requires a dependency from `IbudoDiffRuntime` to app shell, pane runtime, browser runtime, or Git services.

## Task 2: Deterministic SvelteKit/Pierre Renderer Bundle

**Goal:** `IbudoWebAssets` contains a scaffolded and tested SvelteKit renderer plus a reproducible committed adapter-static bundle whose manifest declares every loadable resource.

**Files / Ownership:**

- Create: `IbudoWebAssets/DiffRenderer/web/`
  Scaffold and extend the web project here. Do not predeclare files owned by the Svelte CLI scaffold.
- Create: `IbudoWebAssets/DiffRendererAssetManifest.swift`
- Create: `IbudoWebAssets/DiffRendererAssetCatalog.swift`
- Test: `SwiftPMTests/IbudoWebAssetsSwiftPMTests/`
- Modify: `Package.swift`
- Modify: `justfile`

**Contract Delta:**

- Create `IbudoWebAssets/DiffRenderer/web/`, enter that directory, and run these commands exactly:

```sh
mise exec -- pnpx sv create --template minimal --install pnpm --add eslint prettier --types ts .
mise exec -- pnpx sv add tailwindcss
mise exec -- pnpx sv add sveltekit-adapter="adapter:static"
```

- After scaffolding and applying the add-ons, copy Thelm's web Prettier configuration and install the additional plugins it requires:

```sh
cp /Users/asyl/Documents/Thelm/web/.prettierrc ./.prettierrc
mise exec -- pnpm add --save-dev @trivago/prettier-plugin-sort-imports prettier-plugin-tailwindcss
```

- Copy only `/Users/asyl/Documents/Thelm/web/.prettierrc`. Do not copy Thelm's `.prettierignore`, which contains Thelm-specific generated-file paths.
- Preserve the scaffold's installed `prettier-plugin-svelte`. The copied configuration also requires `@trivago/prettier-plugin-sort-imports`, `prettier-plugin-tailwindcss`, and the Tailwind add-on's `src/app.css`.
- Add these package scripts from Thelm's web project, preserving equivalent scaffold-generated scripts where they already match:

```json
{
  "scripts": {
    "build": "vite build",
    "check": "svelte-kit sync && svelte-check --tsconfig ./tsconfig.json",
    "check:format": "prettier --check .",
    "lint": "eslint .",
    "format": "prettier --write .",
    "test": "vitest run",
    "test:watch": "vitest"
  }
}
```

- Do not copy Thelm's `check:tests` script unless this renderer independently introduces and owns an equivalent `tsconfig.tests.json`.
- Treat the resulting SvelteKit structure as the web-project baseline. Do not replace scaffold-generated configuration with a separately invented project shape.
- Pin `@pierre/diffs` exactly to 1.2.12 and import its vanilla `CodeView` and worker entry points. Do not import `@pierre/diffs/react`.
- Use the scaffolded SvelteKit project as the presentation adapter, retain Tailwind CSS and adapter-static, and configure relative production asset URLs. Create the Pierre worker as an emitted module-worker URL, not a blob.
- Render structured unified documents with stable native file/hunk/line IDs, incremental items, visible loading/receiving/rendering/ready states, collapsed large/generated/deletion-heavy states, and binary/unrenderable/long-line/parse-failed/stale/degraded fallbacks.
- Keep status, progress, additions/deletions, fallback reasons, selection, and focus understandable without color alone. Use semantic regions, headings, controls, and status announcements.
- Maintain a normalized source-text index independent of Pierre Shadow DOM. Selection anchors, copy ranges, full-document find, and scroll targeting resolve through that model.
- Create a bounded two-worker pool and 32-entry result cache using injectable limits. Replacement and release terminate workers and discard obsolete highlight work.
- Worker or highlighting failure preserves readable bounded plain text and emits a typed failure/progress event; it does not blank the document.
- Capabilities gate every action request. Disabled mutation/comment capabilities emit no action intent.
- Expand-all skips unrenderable files and does not eagerly expand policy-collapsed large files. Stale state disables mutation capabilities while preserving content identity.
- Provide deterministic fixtures for normal, multi-file, renamed, binary, generated, large, long-line, deletion-heavy, malformed, stale, parse-failed, no-newline, and worker-failure cases.
- Build a custom manifest containing protocol version, entry HTML, build identity, and each resource's relative path, SHA-256, MIME type, and role. It must explicitly identify worker assets.
- Configure adapter-static to emit the production bundle under `IbudoWebAssets/DiffRenderer/web/build/`, including `ibudo-diff-renderer-manifest.json`, and commit that output. Normal Xcode/Swift builds never invoke the frontend toolchain.
- Add explicit `just` recipes that run from `IbudoWebAssets/DiffRenderer/web/`:
  - `diff-renderer-install` runs the frozen pnpm install through mise.
  - `diff-renderer-check` runs `mise exec -- pnpm check`, `mise exec -- pnpm check:format`, and `mise exec -- pnpm lint`.
  - `diff-renderer-format` runs `mise exec -- pnpm format`.
  - `diff-renderer-test` runs `mise exec -- pnpm test`.
  - `diff-renderer-build` runs `mise exec -- pnpm build`.
  - `diff-renderer-verify` runs `mise exec -- node scripts/verify-bundle.mjs`.
- `diff-renderer-format` is never part of automated verification because it mutates authored files.
- Bundle verification rejects missing/undeclared files, absolute asset URLs, network URLs, missing workers, hash/MIME mismatches, React production inputs, and `@pierre/diffs/react` inputs.

**Required Evidence:**

- Before scaffolding, `just diff-renderer-check` and `just diff-renderer-test` must fail because `IbudoWebAssets/DiffRenderer/web/` does not exist.
- After implementation:

```sh
just diff-renderer-install
just diff-renderer-check
just diff-renderer-test
just diff-renderer-build
just diff-renderer-verify
swift test --filter IbudoWebAssetsSwiftPMTests
```

- `diff-renderer-check` proves Svelte/TypeScript checking, Prettier conformance, and ESLint conformance without rewriting files.
- `diff-renderer-format` remains available for intentional formatting fixes but is not run as completion evidence.
- Web tests prove every required fixture state, progress announcements, semantic labels, keyboard traversal, typed selection/focus/restore events, capability gating, normalized-model find/copy, worker fallback, and cleanup.
- `diff-renderer-verify` performs two clean adapter-static builds into disposable directories and proves byte-identical manifest-declared output for unchanged source/tool versions.
- The bundle verifier validates every declared relative path, SHA-256, MIME type, and role; rejects missing or undeclared files; requires the entry HTML, styles, chunks, Pierre worker, highlighting assets, and license evidence; rejects absolute or network asset URLs; rejects React and `@pierre/diffs/react` production inputs; and excludes fixture/source content from production metadata.
- The generated module graph must show Svelte, vanilla Pierre, and the worker entry, and must show no React or Pierre React entry in production output.
- Swift tests decode the committed manifest from `IbudoWebAssets/DiffRenderer/web/build/`, verify every hash/MIME/role, resolve the same resource bytes through the SwiftPM bundle, and reject traversal or undeclared paths.

**Implementation Guidance:**

- Keep scaffolded/authored source and generated output visibly separate under `IbudoWebAssets/DiffRenderer/web/`; only adapter-static output under `web/build/` is consumed as the committed production bundle.
- Use web-side schemas corresponding to the Swift raw-value contracts. Reject malformed documents before touching Pierre.
- Keep test-only fixture payloads out of the production manifest unless a hosted proof explicitly injects them from native tests.
- License evidence for Pierre and shipped transitive assets must be included in the committed asset set or repository-standard notices.

**Allowed Freedom:**

- Choose the web test DOM implementation and component test library, but pin it in the lockfile.
- Split Svelte components by presentation state or interaction ownership.

**Do Not Change:**

- Do not add a server, network fetch, arbitrary URL handling, browser storage, Git calls, native commands, or clipboard API.
- Do not expose Changes-pane chrome or split rendering.

**Replan If:**

- Pierre 1.2.12 cannot provide the approved vanilla `CodeView` or module-worker surface under the pinned toolchain. Stop and surface the incompatibility; do not upgrade Pierre or switch renderer libraries silently.
- A production graph requires React code to execute the selected vanilla path.

## Task 3: Bundle-Only WebKit Shell And Security Proof

**Goal:** A real WKWebView loads the complete committed renderer graph through a manifest-allowlisted custom scheme, with no server, network request, or user-file exposure.

**Files / Ownership:**

- Create: `IbudoDiffRuntime/DiffRendererSchemeHandler.swift`
- Create: `IbudoDiffRuntime/DiffRendererWebView.swift`
- Create: `IbudoDiffRuntime/DiffRendererDiagnostics.swift`
- Test: `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/DiffRendererSchemeHandlerSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/DiffRendererWebViewPolicySwiftPMTests.swift`
- Test: `IbudoTests/DiffRendererBundleWebKitTests.swift`
- Modify: `Package.swift`
- Modify: `project.yml`
  Adds `DiffRendererBundleWebKitTests.swift` only to `IbudoComponentTests`, excludes it from `IbudoUnitTests` and every other test target, and gives the component host its `IbudoDiffRuntime` dependency and committed `IbudoWebAssets/DiffRenderer/web/build/` resources. An equivalent Task-3-owned bundled-resource host/catalog root remains allowed for the resource proof. App and integration-host resource membership remains Task 6 work.

**Contract Delta:**

- Register one `ibudo-diff` scheme and serve only `ibudo-diff://bundle/<manifest-path>` resources.
- Canonicalize and validate every request path. Reject traversal, query-based resource selection, unknown hosts, unknown files, hash mismatches, and unsupported methods.
- Return manifest-declared MIME types and bounded response bodies. Never grant directory access or resolve repository/user paths.
- Configure a nonpersistent `WKWebsiteDataStore`, disable JavaScript-created windows, allow Web Inspector only in debug builds, and install no filesystem/network/storage/clipboard/Git/command APIs.
- Allow the manifest entry as the only main-frame destination. Cancel external, unknown-scheme, subframe-navigation, and new-window attempts; report external links to an injected native policy without navigating.
- Enforce an outbound-resource policy at runtime that denies external network and subresource requests, including renderer `fetch` and dynamically created loads, while allowing only the manifest-declared custom-scheme graph. Navigation allowlisting alone is insufficient evidence for this boundary.
- Accept bridge messages only from the installed handler and main frame. Task 4 adds document semantics; this task proves the ready shell and rejects other messages.
- On load failure or missing/invalid resource, keep the native container alive and expose a typed degraded state with retry availability.
- Emit diagnostic events using IDs, phases, durations, protocol/build identity, and stable failure codes only. Never include patch/source text, absolute repo paths, JavaScript, raw messages, or URLs containing content.

**Required Evidence:**

- Add injected scheme/policy tests first; they must fail before the handler exists.
- After implementation:

```sh
swift test --filter IbudoDiffRuntimeSwiftPMTests.DiffRendererSchemeHandlerSwiftPMTests
swift test --filter IbudoDiffRuntimeSwiftPMTests.DiffRendererWebViewPolicySwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBundleWebKitTests
```

- Generated-project membership assertions prove `DiffRendererBundleWebKitTests.swift` belongs only to `IbudoComponentTests`; its focused selector must execute a nonzero test count.
- The real-WKWebView test proves the production entry, relative chunks, CSS, Pierre `CodeView`, module worker, and required highlighting assets load from the component host's bundled resources through the custom scheme with no HTTP listener and no network request.
- Tests prove correct MIME types, manifest hash checks, traversal/unknown path refusal, external-navigation denial, enforced refusal of external `fetch` and representative dynamic script/style/image or equivalent subresource attempts, subframe-message denial, nonpersistent storage, debug-only inspector policy, and missing-resource degradation.
- Record main-thread responsiveness while loading the shell/module/chunk/worker graph and reaching shell ready. Structured normal-fixture delivery, batching responsiveness, and numeric transport/render budget validation remain Task 4 work.

**Implementation Guidance:**

- Inject the asset catalog and web-view factory so SwiftPM tests do not need live WebKit for every policy branch.
- Use weak message/delegate proxies and expose explicit detach methods from the first implementation; Task 5 proves complete teardown.

**Allowed Freedom:**

- The runtime may use one internal origin host other than `bundle` if all URLs and tests use the same allowlisted value.
- MIME mapping may live in `IbudoWebAssets` if the manifest remains authoritative.

**Do Not Change:**

- Do not reuse `IbudoBrowserRuntime`, browser profiles, arbitrary navigation, persistent storage, or `loadFileURL`.
- Do not begin app-shell integration before this real-WebKit proof passes.

**Replan If:**

- The shipping WKWebView cannot load the emitted module worker through the custom scheme. Stop and document the observed failure; do not add blob scripts, a server, broad file access, or a network exception.
- WebKit requires an undeclared generated asset at runtime.

## Task 4: Bounded Bridge, Renderer Interaction, And Spike Gate

**Goal:** Native code delivers structured documents in acknowledged bounded batches, cancels stale work, validates typed renderer events, and proves normal/large interactions in real WKWebView.

**Files / Ownership:**

- Create: `IbudoDiffRuntime/DiffRendererBridge.swift`
- Extend: `IbudoDiffRuntime/DiffRendererWebView.swift`
- Extend: `IbudoDiffRuntime/DiffRendererDiagnostics.swift`
- Test: `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/DiffRendererBridgeSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/DiffRendererDiagnosticsSwiftPMTests.swift`
- Test: `IbudoTests/DiffRendererBridgeWebKitTests.swift`
- Modify: renderer bridge endpoint/tests under the scaffolded `IbudoWebAssets/DiffRenderer/web/` source layout.
- Modify: `project.yml`
  Adds `DiffRendererBridgeWebKitTests.swift` only to `IbudoComponentTests` and excludes it from `IbudoUnitTests` and every other test target. Task 4 owns only incremental dependency or resource membership that its bridge proof needs beyond the `IbudoDiffRuntime` dependency and renderer resources established in Task 3.

**Contract Delta:**

- Before `ready`, provide the renderer instance a structured, non-document identity bootstrap containing pane, document, request, and generation identity. The bootstrap is tied to renderer creation, carries no patch/source content or content-bearing URL, and uses no executable string interpolation. The concrete structured bootstrap mechanism remains an implementation choice.
- Wait for a compatible main-frame `ready` event that echoes the bootstrapped identity before delivery. Reject ready events that are unbootstrapped, stale, or identity-mismatched.
- Deliver `beginDocument`, ordered `appendItems`, `completeDocument`, `updateOptions`, `restoreHints`, `cancelRequest`, and later `release` through structured WebKit arguments. Never interpolate source text into executable JavaScript.
- Encode batches to enforce both the 262,144-byte and 128-item starting caps before dispatch. Oversized individual values follow typed long-line/raw-fallback policy rather than bypassing the cap.
- Require matching request, pane, document, generation, and sequence acknowledgement before sending the next batch.
- A newer generation sends cancellation, stops remaining old batches, discards late acknowledgements/events, and begins only after current readiness is valid.
- Validate every renderer event against current identity and protocol. Reject malformed, unknown, incompatible, subframe, stale, and mismatched events without state mutation or crash.
- Forward valid typed intents to an injected native consumer. `.04` registers no action handler and executes no copy, Git mutation, navigation, or composer action.
- Accept progress, selection, focused target, and restore hints as transient renderer state. Restore hints contain stable IDs/positions only and never payload text.
- Establish large/unrenderable classification and source-model interaction behavior using the starting budget table. Normal renders immediately; large starts collapsed; unrenderable stays metadata-only; `requestMoreContent` is the only continuation intent.
- Inject the Task-1 source-neutral `DiffDocumentProviding` interface directly into the runtime bridge. Route a validated `requestMoreContent` through its generation-safe continuation request/result contract, independently of the Task-6 app coordinator. Any returned continuation remains tied to the current request, pane, document, and generation and is delivered through the same bounded acknowledged bridge; stale continuation results are discarded. A policy state with no continuation must expose a bounded readable fallback and must not present a nonfunctional load control. Other valid action intents continue to use the injected native intent consumer. This flow consumes only injected structured documents in `.04` and does not acquire live Git data.
- Preserve readable bounded content when the worker or render promise fails.

**Required Evidence:**

- Add injected bridge tests first; they must fail before sequencing exists.
- After implementation:

```sh
swift test --filter IbudoDiffRuntimeSwiftPMTests.DiffRendererBridgeSwiftPMTests
swift test --filter IbudoDiffRuntimeSwiftPMTests.DiffRendererDiagnosticsSwiftPMTests
just diff-renderer-test
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBridgeWebKitTests
```

- Generated-project membership evidence proves `DiffRendererBridgeWebKitTests.swift` belongs only to `IbudoComponentTests`; the focused component command must execute a nonzero test count so omission cannot pass silently.
- Injected tests use the runtime-level `DiffDocumentProviding` interface directly and prove identity bootstrap before ready, ready identity echo and mismatch refusal, readiness gating, byte/item batching, ordered acknowledgement, mismatched acknowledgement refusal, stale-generation cancellation, replay eligibility, event validation, capability gating, generation-safe continuation routing and delivery, unavailable-continuation fallback, other-intent forwarding, and redaction.
- Real-WKWebView tests prove a normal one-batch fixture and large multi-batch fixture complete in order; a `requestMoreContent` event reaches the injected runtime-level provider and its generation-safe continuation renders through acknowledged batches; a superseding generation cancels the first; progress remains observable; and a scheduled main-actor sentinel runs between batches.
- Real-WKWebView tests prove keyboard selection anchors, typed-range copy intent, full-document find/scroll targeting, and restore hints for normal and large virtualized fixtures without Shadow DOM scraping.
- Prove all numeric starting defaults in the budget table. If any default fails responsiveness, correctness, or bounded fallback, stop and update this plan with measured replacements before Task 5.

**Implementation Guidance:**

- Centralize transport and render budgets in injected values shared by classification and tests.
- Keep acknowledged batching as transport framing. Do not turn the renderer into the authority for missing repo data.
- Use cancellation tokens/generation checks on both sides so obsolete highlighting and layout stop promptly.

**Allowed Freedom:**

- Batch packing may be file-, hunk-, or line-aware as long as stable order and hard caps are preserved.
- Acknowledgements may use reply-capable script messages or structured async-JavaScript results, provided identity validation is equivalent.

**Do Not Change:**

- Do not add live Git data, action dispatch, clipboard execution, composer integration, or split mode.
- Do not proceed to broad app integration with an unproven or silently changed budget.

**Replan If:**

- A single valid line or metadata item cannot fit the transport cap without losing the bounded fallback explanation.
- WebKit ordering or cancellation cannot be proven without blocking the main actor.

## Task 5: Pane-Keyed Runtime Lifecycle, Recovery, And Diagnostics

**Goal:** One native runtime handle owns each live diff pane's WKWebView, transient renderer state, recovery, focus, and complete teardown.

**Files / Ownership:**

- Create: `IbudoDiffRuntime/DiffRendererRuntimeHandle.swift`
- Create: `IbudoDiffRuntime/DiffRendererRuntimeStore.swift`
- Extend: `IbudoDiffRuntime/DiffRendererWebView.swift`
- Extend: `IbudoDiffRuntime/DiffRendererDiagnostics.swift`
- Test: `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/DiffRendererRuntimeHandleSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoDiffRuntimeSwiftPMTests/DiffRendererRuntimeStoreSwiftPMTests.swift`
- Extend/Test: `IbudoTests/DiffRendererBridgeWebKitTests.swift`
  Adds real-WKWebView release/worker teardown evidence to the Task-4-owned component-test file.

**Contract Delta:**

- Add pane-keyed `prepareHandle`, lookup, visibility, focus, release, and reconciliation behavior matching the approved store contract.
- Create lazily on first Changes render and reuse the same handle across SwiftUI updates, tab switches, pane moves, detachment, and temporary hiding.
- Hidden handles remain alive while their pane content is live, disallow implicit focus, and hide their accessibility subtree. Showing does not recreate them.
- WebKit accepts keyboard focus only after an injected native pane-focus claim succeeds. Failed/not-yet-attached focus remains pending without stealing focus.
- A new document generation supersedes current bridge/render/highlight work and preserves valid restore hints by stable IDs.
- Release removes message handlers/delegates/observers, cancels delivery and render tasks, sends release when possible, terminates workers, stops loading, detaches the host view, and releases WebKit references.
- Reconciliation releases handles absent from the live diff-pane ID set.
- One web-content process termination recreates the renderer and replays the current native document once for the current generation. A repeated termination degrades the pane and stops recovery loops.
- Retry creates a fresh renderer and requests current native data. It never promotes renderer state or cached payloads to truth.
- Diagnostics distinguish open, ready, progress, completion, failure, recovery, retry, cancellation, release, and orphan reconciliation while preserving redaction.

**Required Evidence:**

- Add lifecycle tests first; they must fail before handle/store ownership exists.
- After implementation:

```sh
swift test --filter IbudoDiffRuntimeSwiftPMTests.DiffRendererRuntimeHandleSwiftPMTests
swift test --filter IbudoDiffRuntimeSwiftPMTests.DiffRendererRuntimeStoreSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/DiffRendererBridgeWebKitTests
```

- Tests prove one handle per pane ID, lazy creation, same-pane reuse, hide/show, focus authorization, pending focus, move/detach identity preservation, generation supersession, one bounded recovery/replay, repeated-termination degradation, retry, close, orphan reconciliation, and idempotent release.
- Native weak-reference and task-lifecycle tests prove no web view, script handler, delegate, observer, bridge task, runtime handle, or other native runtime owner survives release after the test drains scheduled main-actor work.
- Renderer-side instrumentation and web tests prove release/replacement terminates the Pierre worker pool and discards obsolete highlight work. Real-WKWebView release evidence confirms those renderer teardown signals complete without late highlight results or bridge events; JavaScript `Worker` objects are not treated as Swift weak-reference subjects.
- Diagnostics tests prove all allowed identity/phase fields and reject patch text, source content, selection text, full absolute repo paths, JavaScript, and raw bridge bodies.

**Implementation Guidance:**

- Keep the runtime host view inside `IbudoDiffRuntime`; SwiftUI will only adopt it.
- Follow browser store injection and pane-keyed ownership patterns, but keep diff-specific policy independent.
- Keep native loading/degraded UI and renderer accessibility mutually exclusive.

**Allowed Freedom:**

- Visibility and focus may be one handle state machine or separate narrow coordinators.
- Restore-hint throttling is allowed if the last valid hint is flushed before release and contains no content.

**Do Not Change:**

- Do not persist WKWebView, workers, documents, bridge batches, selection text, or runtime caches.
- Do not add memory-pressure unloading policy beyond explicit release/reconcile behavior.

**Replan If:**

- Bonsplit move/detach produces a new pane content ID. Stop and reconcile against the pane identity contract instead of keying by slot/view identity.
- WebKit process recovery cannot be bounded to one attempt per current generation.

## Task 6: App-Shell Injection, Composition, And Hosted Evidence

**Goal:** Existing Changes panes render through the reusable runtime, app lifecycle owns release/reconciliation, and both app bundles contain the complete renderer resources without adding live Git behavior.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Create: `IbudoAppShell/Git/DiffRendererNativeHost.swift`
- Modify: `Ibudo/TerminalRuntimeBootstrap.swift`
- Create: `Ibudo/RuntimeComposition/DiffRuntimeComposition.swift`
- Create: `Ibudo/Runtime/DiffRuntimeCoordinator.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`
- Modify: `Ibudo/Runtime/GitRuntimeCoordinator.swift`
- Modify: `Ibudo/Runtime/WorkspacePaneRuntimeCoordinator.swift`
- Modify: `Ibudo/Runtime/SessionLifecycleRuntimeCoordinator.swift`
- Modify: `IbudoCore/Git/GitFocusedRepoContracts.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore+PaneCreation.swift`
- Modify: `project.yml`
  Keeps `PaneContentRendererTests.swift` in `IbudoUnitTests`; adds `RuntimeLaunchBootstrapDiffRendererTests.swift` only to `IbudoComponentTests` and `DiffRendererHostedAppTests.swift` only to `IbudoIntegrationTests`; and excludes both specialized files from `IbudoUnitTests` and every unintended test target.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+ChangesPane.swift`
- Test: `IbudoTests/PaneContentRendererTests.swift`
  Remains the intended unit-test coverage.
- Test: `IbudoTests/RuntimeLaunchBootstrapDiffRendererTests.swift`
  Includes focused `SessionLifecycleRuntimeCoordinator` app-termination ordering and persistence coverage.
- Test: `IbudoTests/RuntimeLaunchBootstrapGitContextTests.swift`
  Covers the Bonsplit-backed Changes-pane creation path using the shared stable-context comparison.
- Test: `IbudoTests/DiffRendererHostedAppTests.swift`

**Contract Delta:**

- Add `renderChanges` to `PaneContentRenderer`, its initializers, and placeholder construction. Route `.changes` through it and leave all other routing unchanged.
- Keep `DiffRendererNativeHost` generic over a runtime-owned NSView. It relays visibility/focus intent and never imports WebKit, reads assets, owns documents, or interprets bridge events.
- Add a diff runtime assembly beside browser composition, not inside it. Inject asset catalog, WebKit factory, budgets, document provider, intent consumer, diagnostics, and activity recording.
- Adapt the source-neutral `DiffDocumentProviding` contract into app runtime composition here. Task 6 owns the app adapter, coordinator integration, and production provider; Task 4 does not depend on them.
- Production composition provides an explicit unavailable/empty source-neutral document until `.05`. Tests may inject deterministic documents. No production path runs Git or reads repository files.
- The production unavailable provider exposes its bounded readable fallback without a continuation control; injected providers may advertise continuation only when they can fulfill it through the coordinator flow.
- Build a request from `PaneContentID`, `ChangesPaneContext`, current restore hints, provider output, and generation. The provider cannot retarget the captured repo root.
- Define one shared stable-context comparison for `ChangesPaneContext` that excludes mutable best-effort `rendererRestoreState`. Use that same comparison in `GitRuntimeCoordinator`'s Bonsplit-backed pane-creation path and `WorkspaceTabStore.createOrFocusChangesPane`'s fallback path. Preserve all other captured repository, routing, and retargeting semantics. Restore-hint updates must not cause reopening the same stable context to create a duplicate pane, while a genuinely different stable captured context remains distinct.
- Persist only best-effort `ChangesPaneRendererRestoreState` updates through the existing pane-content/session path. Never persist document payloads, selection text, WebKit state, or bridge messages.
- Clicking the runtime surface claims pane keyboard ownership through the existing focus path before WebKit focus. App focus changes update handle focus without recreating it.
- Join all pane-close, tab-close, workspace-delete, restore, and reconciliation callbacks already used by browser/file runtimes. Close releases immediately; reconciliation removes any orphan missed by a callback.
- On app termination, first commit pending valid best-effort restore hints from still-live diff handles to their pane records, then flush session persistence, then release and reconcile all diff runtime handles. Repeated termination/release is idempotent. This ordering must not persist document payloads, bridge/runtime state, selection text, or WebKit state, and does not change unrelated browser teardown.
- Convert renderer failure/recovery/retry evidence into redacted runtime traces and meaningful `.git` activity events. Routine progress does not spam Activity Log.
- Missing/invalid assets, incompatible protocol, render failure, worker failure, process termination exhaustion, and rejected retry leave the pane open in a concise degraded state.
- Copy/navigation/hunk/comment intents remain forwarded to the injected app-owned consumer only. The ordinary `.04` consumer leaves capabilities disabled and performs no action.
- Add the committed `IbudoWebAssets/DiffRenderer/web/build/` resources to both `Ibudo` and `IbudoDebug`, plus the integration host that inspects or loads them. Task 3 owns component-host bundled-resource membership.

**Required Evidence:**

- Add routing/composition tests first; they must fail because `.changes` still uses the placeholder and no runtime assembly exists.
- After implementation:

```sh
just generate
swift test --filter IbudoPaneRuntimeSwiftPMTests.WorkspaceTabStoreSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapGitContextTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapDiffRendererTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/DiffRendererHostedAppTests
just build
just build-debug-app
```

- Routing tests prove `.changes` uses only the dedicated closure and existing terminal/file/browser routes are unchanged.
- Generated-project membership assertions prove `PaneContentRendererTests.swift` remains in `IbudoUnitTests`, `RuntimeLaunchBootstrapDiffRendererTests.swift` belongs only to `IbudoComponentTests`, and `DiffRendererHostedAppTests.swift` belongs only to `IbudoIntegrationTests`. Each listed focused selector must execute a nonzero test count.
- Focused pane-runtime and app-runtime tests prove that reopening after restore hints change focuses the original Changes pane through both the Bonsplit-present and WorkspaceTabStore fallback paths, while genuinely different stable captured context creates a distinct pane in each path.
- Component tests prove lazy preparation, captured context/provider identity, unavailable production default, fixture injection, focus-before-WebKit, hide/show, move/detach reuse, restore-hint updates, retry, close, tab/workspace reconciliation, and redacted trace/activity routing.
- Focused app-termination tests begin with live diff handles and pending restore hints, prove hints commit while those handles remain available, prove the session flush observes the updated pane records before all diff handles release/reconcile, and prove repeated termination is idempotent. Persisted evidence contains only allowed restore hints and no document payload or renderer/runtime state.
- Hosted tests prove `IbudoDebug.app` loads the renderer from its own resources without a server/network; a structured fixture reaches ready; progress/fallback is observable; and missing resource produces native degraded state.
- The renderer verifier resolves fresh `Ibudo.app` and `IbudoDebug.app` product paths from their respective builds in the shared DerivedData and inspects those exact bundles. Both contain the manifest, entry HTML, every declared script/style/static resource, the Pierre worker, license evidence, and matching hashes. No undeclared renderer files or React production inputs are present.
- The hosted test must not run Git, mutate a repository, or claim user-owned visual/keyboard acceptance.

**Implementation Guidance:**

- Extend current runtime input grouping with a focused `Diff` group instead of adding unrelated parameters to browser or Git groups.
- Reuse the established app focus and session replacement paths. Keep WebKit-specific calls inside `IbudoDiffRuntime`.
- Use one activity event for a user-visible failure/recovery transition, not for every bridge phase.

**Allowed Freedom:**

- Diff runtime coordination may be a separate coordinator or a narrow extension of `GitRuntimeCoordinator` only if `IbudoDiffRuntime` remains independent and `.05` responsibilities do not leak in.
- The unavailable production document wording may follow existing pane failure presentation conventions.

**Do Not Change:**

- Do not alter `git.open_changes`, captured repo routing, sidebar behavior, browser runtime, file-preview runtime, action registration, or Git services except for the new renderer injection/lifecycle call sites and the narrow shared Changes-context identity comparison at the two existing pane-creation seams. That comparison must not change capture or retargeting semantics.
- Do not update the completion tracker or create a completion document during implementation unless separately requested.

**Replan If:**

- App integration requires live Git acquisition to show a coherent state. Keep the explicit unavailable/empty provider and defer acquisition to `.05`.
- A passive AppShell host cannot preserve the runtime-owned NSView across the existing Bonsplit lifecycle without taking WebKit ownership.

## Final Verification

Run frontend verification first so Swift/Xcode consume the exact committed bundle being evaluated:

```sh
just diff-renderer-install
just diff-renderer-check
just diff-renderer-test
just diff-renderer-build
just diff-renderer-verify
```

Then run pure modules:

```sh
just swiftpm-test
```

Run generated-project and Xcode evidence through the shared DerivedData recipes:

```sh
just generate
just unit-test
just component-test
just integration-test
just build
just build-debug-app
```

Resolve the fresh production and debug product paths from these builds in the shared DerivedData, then inspect those exact bundles with the renderer verifier. Use `xcodebuild -showBuildSettings` only through a `just` recipe if a new reusable inspection recipe is needed. Evidence must show:

- manifest and every declared resource exist in `Ibudo.app` and `IbudoDebug.app`;
- hashes, MIME types, entry, chunks, styles, worker, highlighting assets, and licenses match;
- no network/server dependency exists, and real-WKWebView adversarial external fetch and representative dynamic subresource attempts are denied;
- no React or `@pierre/diffs/react` production input exists;
- no repository path, patch text, or fixture source content appears in manifest metadata or runtime traces.

Run repository policy checks:

```sh
swiftlint lint --no-cache --only-rule file_length
git diff --check
```

Final automated evidence must cover all catalog criteria:

| Catalog criterion | Completion evidence |
| --- | --- |
| Diff renderer loads from bundled app resources. | Deterministic committed bundle, manifest allowlist/hash tests, real-WKWebView entry/chunk/style/worker load, both-app bundle inspection, and missing-resource degradation. |
| Renderer receives structured diff payloads. | Codable/schema tests, structured pre-ready identity bootstrap and echoed ready identity, bounded acknowledged batches, cancellation and stale rejection, typed events/intents, and normal/malformed real-WebKit fixtures. |
| Large diff loading has visible progress or bounded fallback. | Budget boundary tests, main-actor sentinel evidence, large/binary/generated/deletion-heavy/long-line/parse-failed fixtures, progress events, request-to-native-provider-to-acknowledged-render continuation evidence, unavailable-continuation policy evidence, and capped fallbacks. |
| Renderer lifecycle is owned by native pane host. | Stable-context pane focus after restore-hint changes, distinct stable-context creation, pane-keyed lazy/reuse/focus/hide/show/move/detach/recovery/retry/close/reconcile tests, native weak-reference teardown, renderer/real-WebKit worker cleanup evidence, and app-termination hint-flush-before-release ordering. |

Before completion, scan relevant production/test/config paths for excluded work without scanning specs/plans:

```sh
rg -n "git diff|git apply|stage_hunk|unstage_hunk|discard_hunk|@pierre/diffs/react|https?://" IbudoCore IbudoWebAssets IbudoDiffRuntime IbudoAppShell Ibudo Package.swift project.yml justfile SwiftPMTests IbudoTests
```

Classify expected test fixture URLs and explicit external-navigation rejection cases; any production Git command, renderer network dependency, Pierre React import, or mutation handler is a scope failure.

Manual visual, keyboard, focus, selection, copy, find, scrolling, fallback readability, and accessibility acceptance remains user-owned. Hand off the built debug app and the deterministic fixture matrix for that review; record automated evidence separately and do not mark those manual checks complete on the user's behalf.
