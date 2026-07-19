# Ibudo Git Changes 04 Design

Date: 2026-07-18
Task: `git-changes.04: Reusable Diff Renderer Host`

## Brainstorm Result

No user-facing clarification is needed before writing this specification.

The task catalog, completion tracker, architecture contracts, pane lifecycle
decision, completed file-preview and Git work, current implementation, and local
and external reference exploration answer the task-level questions.

`git-changes.04` adds the reusable native/WebKit rendering boundary that later
Git surfaces consume. It does not add the full Changes pane workflow.

This design resolves `.04` as follows:

- Add a pane-owned native runtime for bundled diff renderers.
- Build the bundled renderer with Svelte and Pierre Diffs.
- Promote the documented `IbudoWebAssets` boundary for renderer source,
  generated resources, its manifest, and bridge schema.
- Add an isolated `IbudoDiffRuntime` target for WebKit hosting, bridge policy,
  lifecycle, and renderer diagnostics.
- Define versioned, source-neutral structured diff payloads and typed renderer
  intents without adding live Git diff acquisition or mutations.
- Load only bundled resources and reject arbitrary renderer navigation.
- Provide visible progress and bounded fallback behavior for large, binary,
  generated, long-line, deletion-heavy, stale, and parse-failed inputs.
- Prove the host with deterministic renderer fixtures. `git-changes.05` will
  connect live repo diff loading, selected-file state, hunk operations, stale
  patch safety, and the complete Changes pane.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for the `.04` purpose,
  prerequisites, exit criteria, and downstream tasks.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed architecture,
  file-preview, Git foundation, focused-repo, and Git-sidebar work.
- `docs/specs/2026-06-02-ibudo-native-architecture-contract-design.md`.
- `docs/specs/2026-06-02-ibudo-git-and-changes-contract-design.md`.
- `docs/architecture-decisions/04-pane-content-lifecycle.md`.
- `docs/architecture-decisions/08-git-and-changes-architecture.md`.
- `docs/specs/2026-06-02-ibudo-app-shell-03-design.md` for the deferred
  `IbudoWebAssets` boundary.
- `docs/specs/2026-07-01-ibudo-file-preview-02-design.md` and completion.
- `docs/specs/2026-07-06-ibudo-browser-01-design.md`.
- `docs/specs/2026-07-07-ibudo-browser-02-design.md` and completion.
- `docs/specs/2026-07-06-ibudo-git-changes-01-design.md` and completion.
- `docs/specs/2026-07-08-ibudo-git-changes-02-design.md` and completion.
- `docs/specs/2026-07-09-ibudo-git-changes-03-design.md` and completion.
- Current source around `ChangesPaneContext`, `PaneContentRenderer`,
  `BonsplitWorkspaceTabSurface`, `GitRuntimeCoordinator`,
  `BrowserRuntimeStore`, `BrowserRuntimeHandle`, module boundaries, package
  targets, and Xcode resource membership.
- `mise.toml`, which pins Node `24.16.0` and pnpm `11.1.2`.
- Local references under `Documents/{cmux,muxy,t3code,thelm}` for bundled
  WebKit assets, renderer lifecycle, bounded rendering, Svelte/Pierre
  integration, and worker cleanup. The focused scan found no closer applicable
  diff-host pattern in Zed, Warp, macterm, or Ghostty.
- Apple WebKit documentation for bundled file loading, script-message handling,
  custom resource schemes, navigation policy, nonpersistent data stores,
  content-process termination, and async JavaScript calls.
- Current Vite, Pierre Diffs, and mise documentation plus the published
  `@pierre/diffs` package surface.

## Technology Feasibility

The selected stack can satisfy `.04`, with the following ownership and proof
boundaries:

| Need | Evidence | Design consequence |
| --- | --- | --- |
| Use Pierre from Svelte | Pierre publishes a vanilla JavaScript API, including `CodeView`; Thelm directly owns `FileDiff` from a Svelte component. | Svelte wraps `@pierre/diffs`, not the React entry point. No Svelte-specific Pierre package is required. |
| Ship the dependency | The validated stable package is `@pierre/diffs` 1.2.12 under Apache-2.0 with separate vanilla, React, and worker exports. Its package metadata still declares React peer dependencies. | Pin the validated stable version and licenses. Audit the production entry graph so React may exist in the install graph but is not bundled into the Svelte renderer. |
| Render one scalable multi-file surface | Pierre documents `CodeView` as its high-level virtualized multi-file API with incremental items, stable IDs, selection, annotations, gutters, sticky headers, and targeted scrolling. | Use vanilla `CodeView`, stable native item IDs, and imperative `addItems` delivery. Keep Ibudo's size budgets and fallbacks. |
| Keep highlighting responsive | Pierre can show plain text before asynchronous highlighting and offers a worker pool, but labels that pool experimental. Thelm uses `WorkerPoolManager` with a bounded pool and AST cache. | Use the bounded Pierre worker pool as the normal highlighting path. Keep it replaceable, and preserve readable fallback rendering if worker startup or rendering fails. |
| Load all renderer assets offline in WKWebView | Apple provides `WKURLSchemeHandler`; cmux uses it for its bundled Pierre viewer and allowlists emitted chunks and worker assets. | Serve only manifest-declared bundle resources through an Ibudo-specific scheme. Do not rely on unproven `file:` module-worker behavior. |
| Exchange structured native data | WebKit supports structured async-JavaScript arguments and reply-capable script messages. Apple publishes no large-message budget or streaming guarantee for these APIs. | Frame documents into bounded, acknowledged batches. Never interpolate source into JavaScript or send one unbounded document value. |
| Recover native lifecycle failures | WebKit reports navigation failures and web-content process termination; the existing Ibudo browser runtime and cmux demonstrate pane-owned teardown patterns. | The native pane host remains authoritative and performs one bounded recreation. |
| Support selection, copy, find, and keyboard use | Pierre exposes typed selection and scroll targeting, but virtualized offscreen content is not mounted. | Ibudo owns the source-text index. Copy/find must not scrape Pierre Shadow DOM or depend on offscreen DOM. |
| Reproduce frontend commands | `mise exec --` loads tools from `mise.toml`; the configured Node and pnpm versions resolve locally. | Every frontend `just` recipe invokes Node/pnpm through `mise exec --`. |

This validation removes two earlier assumptions: plain `loadFileURL` is not the
selected worker/chunk transport, and a single structured WebKit call is not an
unbounded document transport.

### Required Early Proofs

Before broad app integration, implementation must record three focused proofs
on the shipping macOS WKWebView runtime:

1. A production Vite build loads its main frame, relative chunks, styles,
   Pierre `CodeView`, and module-worker pool entirely through the bundle scheme.
2. Bounded bridge batches preserve order, acknowledge delivery, cancel a stale
   generation, and establish conservative byte/item defaults without visible
   main-thread starvation.
3. Normal and large fixtures preserve keyboard selection, source-model copy,
   and full-document find across virtualized content.

These are implementation evidence and tuning gates, not unresolved product or
architecture questions.

## Catalog Boundary

The `.04` catalog criteria are the authority:

```text
Diff renderer loads from bundled app resources.
Renderer receives structured diff payloads.
Large diff loading has visible progress or bounded fallback.
Renderer lifecycle is owned by native pane host.
```

The host is reusable across Changes panes, commit diffs, stash diffs, and future
local diff surfaces. Reusability means consumers provide typed documents and
receive typed intents. It does not mean `.04` implements every consumer.

The current Git and Changes architecture document contains an older downstream
task-number mapping. Its ownership contracts remain authoritative, but the
current task catalog owns sequencing: `.04` is the reusable host and `.05` is
the full Changes pane.

## Decision

Use two focused modules beneath app composition:

```text
IbudoCore
  -> source-neutral diff document, render policy, bridge envelope,
     renderer intent, progress, restore-hint, and failure contracts

IbudoWebAssets
  -> Svelte/Pierre source
  -> pinned package manifest and lockfile
  -> committed production bundle
  -> resource manifest and bridge protocol version

IbudoDiffRuntime
  -> pane-keyed WKWebView handles
  -> bundled-resource and navigation policy
  -> native-to-renderer delivery
  -> renderer-to-native intent validation
  -> lifecycle, recovery, and diagnostics

Ibudo
  -> runtime composition
  -> Changes-pane renderer injection
  -> native intent consumer boundary

IbudoAppShell / Bonsplit
  -> hosts the runtime-owned NSView
  -> does not own WebKit or renderer lifecycle
```

`IbudoBrowserRuntime` remains the arbitrary-browser runtime. The diff renderer
must not become a browser profile or reuse arbitrary URL navigation policy.
Shared lessons around pane-keyed handles, focus, teardown, and recovery may be
applied without coupling the two surface classes.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Dedicated web-assets and diff-runtime modules | Selected | Preserves the agreed bundled-renderer boundary, isolates WebKit policy, keeps app-shell views passive, and provides a reusable test seam. |
| Add a renderer mode to `IbudoBrowserRuntime` | Rejected | Generic browser navigation, profiles, website data, and metadata ownership differ materially from a bundle-only typed renderer. |
| Host WKWebView directly in `Ibudo` | Rejected | Makes app composition own reusable runtime behavior and weakens unit-test and lifecycle boundaries. |
| Bundle-only custom URL scheme | Selected | Apple provides the API, and local cmux evidence covers Pierre chunks and worker assets. A manifest allowlist keeps the surface smaller than a file-directory grant. |
| `loadFileURL` for the renderer graph | Rejected | It handles ordinary local resources, but the reviewed sources do not prove the complete Vite/Pierre module-worker graph on the shipping WKWebView runtime. |
| App-local HTTP server | Rejected | Adds a listener, lifecycle, and request-authentication surface that a bundle-only scheme does not need. |
| Build a native SwiftUI diff renderer | Rejected | Contradicts the agreed Svelte/Pierre WebKit direction and discards the reference evidence behind that decision. |
| Add the full live Changes pane now | Rejected | Repo diff acquisition, selected-file orchestration, hunk actions, stale patch safety, and complete Changes UI belong to `.05`. |

## Scope

Included:

- Promote `IbudoWebAssets` from a documented future boundary to a real target
  with renderer source, generated resources, a manifest, and focused tests.
- Add `IbudoDiffRuntime` as the WebKit-owning runtime target.
- Add source-neutral native contracts for structured diff documents, files,
  hunks, lines, fallback content, capabilities, progress, intents, and failures.
- Add a versioned native/renderer bridge with readiness, current-generation
  delivery, acknowledgements, progress, typed intents, and bounded failures.
- Add a pane-content-ID-keyed runtime store and handles with lazy creation,
  reuse, focus, hide/show, reconciliation, process recovery, and teardown.
- Load the renderer from bundled app resources with the narrowest resource
  access that supports the generated bundle.
- Add a Svelte/Pierre renderer for structured unified diffs and explicit
  fallback states.
- Add deterministic normal, multi-file, binary, generated, large, long-line,
  deletion-heavy, malformed, stale, and parse-failed fixtures.
- Add a dedicated Changes renderer injection seam to the existing pane renderer
  and composition path.
- Add renderer trace and activity evidence without recording patch or file
  contents.
- Add deterministic web-asset build and bundle verification paths.

Excluded:

- Running `git diff` or any other Git command.
- Parsing live Git patch output or refreshing repo diff caches.
- Full Changes-pane file rail, toolbar, mode selector, selection orchestration,
  or unavailable-repo recovery flow.
- File-level, hunk-level, or line-level stage, unstage, discard, or patch
  application.
- Stale-patch validation against a live repository.
- Commit-history, file-history, stash, branch/range, or PR diff acquisition.
- PR review panes, GitHub comments, or persistent review threads.
- Composer comment-chip creation or persistence.
- Remote Git or remote diff rendering.
- Renderer-owned Git state, mutations, storage, command authority,
  confirmations, pane identity, or diagnostics truth.
- Line-level staging.
- A general-purpose embedded web framework or app-local web server.
- Automatic web dependency installation during an ordinary Xcode build.

## Route Through Completed Work

Use the completed seams directly:

- Keep `ChangesPaneContext` as the captured pane identity and restore-intent
  record. `.04` does not reopen repo capture or retargeting rules.
- Keep `GitRuntimeCoordinator` and the shipped `git.open_changes` path as the
  authority for creating and focusing captured Changes panes.
- Extend `PaneContentRenderer` with a dedicated Changes renderer closure rather
  than handling `.changes` through the generic placeholder.
- Keep Bonsplit and SwiftUI as hosts of runtime-owned views. Moving or hiding a
  pane must not recreate its renderer handle.
- Follow file-preview's explicit loading, failure, focus handoff, stale-result,
  restore, and teardown patterns where they fit.
- Follow browser runtime's pane-keyed handle store, injected factory, focus, and
  observer cleanup patterns without importing its URL/profile policy.
- Keep `IbudoServices` as the future producer of parsed Git diff documents.
  `.04` accepts documents through an injected provider/test boundary and does
  not shell out.
- Use existing diagnostics and activity contracts for renderer failures and
  recovery evidence.
- Preserve current session behavior: renderer restore hints are best effort;
  rendered payloads and WebKit instances are never persisted.

## Module Boundaries

### IbudoCore

Owns platform-independent value contracts only:

```text
DiffDocument
  documentID
  sourceKey
  generation
  files[]
  summary
  renderPolicy
  capabilities

DiffFile
  fileID
  displayPath
  oldDisplayPath?
  status
  stats
  language?
  binary
  generated
  sizeClass
  sizeReasons[]
  hunks[]?
  fallback?

DiffHunk
  hunkID
  header
  oldRange
  newRange
  lines[]

DiffLine
  lineID
  kind
  oldLineNumber?
  newLineNumber?
  content

DiffFallback
  metadataOnly
  loadRequired
  boundedRawPatch
  unavailable
```

Native contracts use Ibudo domain terms and do not expose Pierre-specific
component or worker types. The web adapter converts native payloads into the
current Pierre API shape.

### IbudoWebAssets

Owns:

- Svelte renderer source and styles.
- The Pierre Diffs dependency and adapter.
- A committed pnpm lockfile.
- The repository `mise.toml` as the Node and pnpm runtime source of truth.
- A deterministic production build using relative asset URLs.
- Committed generated resources used by Swift/Xcode builds.
- A manifest containing bridge protocol version, entry HTML, asset identity,
  and build identity.
- Web-side schema validation and component tests.

The package manager is pnpm, and `mise.toml` is the sole Node and pnpm version
authority. Normal Swift/Xcode builds consume committed resources and do not
invoke Node or install packages. Explicit frontend recipes run through
`mise exec --` and fail if the generated bundle is incomplete.

### IbudoDiffRuntime

Owns:

- WebKit configuration and resource loading.
- One live renderer handle per live diff pane content ID.
- The bridge handler and weak handler proxy.
- Readiness and protocol-version negotiation.
- Current request/generation identity.
- Native payload delivery and renderer acknowledgement.
- Intent validation and forwarding to an injected native consumer.
- Renderer focus, visibility, process recovery, release, and diagnostics.

It depends on `IbudoCore`, `IbudoDiagnostics`, and `IbudoWebAssets`, plus AppKit
and WebKit. It does not depend on app shell, commands, storage, pane runtime,
browser runtime, terminal runtime, or Git services.

### Ibudo And IbudoAppShell

`Ibudo` creates the runtime store, injects the Changes renderer, forwards typed
intents to the app-owned consumer boundary, and reconciles live pane IDs.

`IbudoAppShell` adds only the dedicated renderer closure and NSView host. It does
not import WebKit or access generated assets directly.

## Asset Build And Loading

The renderer source and generated bundle live under `IbudoWebAssets`. The exact
folder names belong to the implementation plan, but source and generated output
must be visibly separate.

Build rules:

- Use Svelte, Vite, Pierre Diffs, `pnpm`, and a committed lockfile.
- Import the vanilla `@pierre/diffs` entry point and adapt `CodeView` directly;
  do not depend on `@pierre/diffs/react`.
- Pin the validated stable Pierre version exactly. The validation snapshot is
  `@pierre/diffs` 1.2.12; an upgrade reruns the bundle, worker, bridge, and
  interaction proofs.
- Configure generated asset references as relative paths.
- Commit generated production assets so Xcode and SwiftPM builds are
  self-contained.
- Add explicit `just` recipes for installing/updating dependencies, building,
  testing, and verifying the renderer. Every frontend recipe runs pnpm or Node
  as `mise exec -- pnpm ...` or `mise exec -- node ...`; no frontend recipe
  invokes a bare `pnpm` or `node` executable.
- Do not run dependency installation or the web build implicitly during every
  Swift compilation.
- Add generated resource membership through `project.yml`, regenerate the
  Xcode project, and include resources in both app configurations.
- Verify the built app bundle contains the manifest, entry HTML, scripts,
  styles, worker assets, and required static resources.
- Verify the production module graph does not include React or
  `@pierre/diffs/react`, even if pnpm installs Pierre's declared React peers.

The runtime registers one Ibudo-specific bundle scheme with
`WKWebViewConfiguration.setURLSchemeHandler`. The scheme handler serves only
manifest-declared generated resources, rejects traversal and unknown paths,
returns correct MIME types, and does not expose repository or user-directory
files. The main frame, relative module chunks, styles, and static assets all
resolve within that origin.

The Pierre worker is emitted as an explicit Vite asset. The renderer creates a
bounded `WorkerPoolManager` as its normal syntax-highlighting path and creates
module workers only from the manifest-declared bundle-scheme URL. This matches
the working local cmux pattern and avoids a blob-script exception. Cleanup
terminates the pool. Pool size and AST-cache limits are centralized and
injectable; their defaults are implementation-spike results rather than copied
blindly from Thelm. Worker failure leaves bounded plain-text or main-thread
rendering available; it cannot make the document unusable.

## Bridge Protocol

The bridge is versioned independently from the app version.

Native-to-renderer envelope:

```text
DiffRendererRequestEnvelope
  protocolVersion
  requestID
  paneContentID
  documentID
  generation
  sequence
  operation
  payload
  options
```

Initial operations:

- `beginDocument`
- `appendItems`
- `completeDocument`
- `updateOptions`
- `restoreHints`
- `cancelRequest`
- `release`

The host waits for a main-frame `ready` message with a compatible protocol
version before delivering the current document. `beginDocument` sends metadata,
expected counts, options, and fallback policy. One or more bounded `appendItems`
calls add stable file/diff items, and `completeDocument` closes the generation.
The renderer resolves each structured call with the matching request,
generation, and sequence acknowledgement before native sends the next batch.
Native rejects a mismatched acknowledgement. A newer generation cancels the
remainder of the old sequence.

Payload delivery uses `callAsyncJavaScript` arguments or an equivalent
structured WebKit API; it must not interpolate patch content into executable
JavaScript strings. Batch byte and item limits are centralized, injected in
tests, and established by a real-WKWebView spike because WebKit documents no
safe unbounded message size. A normal small fixture may fit in one batch, but
the protocol never assumes that a whole document fits in one call.

Renderer-to-native envelope:

```text
DiffRendererEventEnvelope
  protocolVersion
  requestID
  paneContentID
  documentID
  generation
  event
```

Initial events:

- `ready`
- `renderProgress`
- `renderCompleted`
- `renderFailed`
- `restoreHintsChanged`
- `selectionChanged`
- `focusedTargetChanged`
- `requestMoreContent`
- `actionRequested`

`actionRequested` may carry the contract-approved action intents for navigation,
copy, hunk stage/unstage/discard, and comment-chip creation. `.04` validates and
forwards the typed intent but does not register, enable, confirm, or execute
those actions. Capabilities default to disabled unless a later consumer provides
the corresponding native authority.

Every event must match the current pane, document, request, and generation.
Unknown events, incompatible versions, subframe messages, malformed payloads,
and stale generations are rejected and diagnosed without crashing or mutating
app state.

## Renderer Lifecycle

Use a pane-content-ID-keyed store:

```text
DiffRendererRuntimeStore
  prepareHandle(request)
  handle(paneContentID)
  setVisible(paneContentID, visible)
  setFocused(paneContentID, focused)
  releaseHandle(paneContentID)
  reconcile(livePaneContentIDs)
```

Rules:

- Create a handle lazily when a Changes/diff pane first renders.
- Reuse the handle across SwiftUI updates, Bonsplit tab switches, pane moves,
  window detachment, and temporary hiding.
- Keep a hidden handle alive while practical, but disable implicit focus and
  hide its accessibility subtree.
- Clicking the AppKit/WebKit surface moves pane focus through the existing
  Bonsplit focus path before the renderer accepts keyboard focus.
- A newer request or generation cancels/supersedes current renderer work.
- Closing the pane removes script handlers and delegates, cancels current work,
  terminates renderer workers, stops loading, and releases the web view.
- Reconciliation releases orphaned handles whose pane content no longer exists.
- Web-content process termination permits one bounded recreation for the
  current handle generation. Repeated termination degrades the pane instead of
  looping.
- Restore creates a new runtime and reloads current native data. It never
  restores a persisted WebKit object or cached diff payload as truth.

## WebKit Security Policy

The bundled renderer is not a browser:

- Use a nonpersistent `WKWebsiteDataStore`.
- Disable JavaScript-created windows.
- Load only the manifest-declared bundled entry and its relative resources.
- Cancel main-frame navigation away from the bundled renderer.
- Reject or explicitly hand off external links through native policy; do not
  navigate the renderer to them.
- Accept bridge messages only from the main frame and the installed allowlisted
  handler.
- Expose Web Inspector only in debug builds.
- Do not register repository, filesystem, network, storage, clipboard, Git, or
  command APIs in JavaScript.
- Do not place repo contents, patches, or absolute paths in URL query strings,
  logs, manifest files, or generated source.

## Rendering And Visual States

The initial renderer supports unified structured diffs. `displayMode` remains a
versioned option so `.05` can add split mode without replacing the bridge, but
split rendering is not `.04` completion scope.

The web surface owns:

- diff layout and syntax presentation;
- line-number and addition/deletion/context presentation;
- local scroll and viewport state;
- transient file/hunk expansion;
- selection and focused-target presentation;
- bounded virtualization and worker-pool-backed highlighting;
- a normalized source-text index for full-document find and typed-range copy;
- visible progress and fallback presentation.

The web surface does not add Changes-pane chrome, file rails, Git controls, or
consumer-specific headers. The native consumer supplies options and
capabilities.

Required states:

| State | Visible behavior |
| --- | --- |
| Loading shell | Pane-local progress before the bundled renderer is ready. |
| Receiving document | Progress identifies payload delivery without freezing the pane. |
| Rendering | Progress covers layout and highlighting phases; it may be indeterminate where exact completion is unavailable. |
| Ready | Structured files, hunks, lines, and enabled transient interactions render. |
| Large | Metadata and collapsed summary render first; explicit load emits `requestMoreContent`. |
| Binary or unrenderable | Metadata and reason render without attempting text diff layout. |
| Generated or deletion-heavy | Collapsed summary is the default; the provided policy decides whether explicit loading is allowed. |
| Long-line limited | A bounded explanation and safe content subset render instead of unbounded highlighting/layout. |
| Parse-failed | A bounded raw-patch fallback renders when provided, with truncation stated explicitly. |
| Stale | Content remains identifiable but mutation capabilities are disabled by native options. |
| Failed or incompatible | Pane-level degraded state shows a concise failure and native retry path. |

Renderer progress and fallback must remain readable without relying on color
alone.

## Large-Diff Policy

Native contracts describe size classification as `normal`, `large`, or
`unrenderable` with reasons. Renderer policy accepts budgets for total bytes,
file count, line count, maximum line length, highlight work, and raw fallback
length.

Rules:

- Normal documents render immediately.
- Large documents start collapsed and do not eagerly highlight all content.
- Unrenderable documents show metadata and an explanation.
- Binary documents never enter text diff rendering.
- Generated/vendor and deletion-heavy documents start collapsed.
- Extreme single lines use a bounded fallback rather than unbounded horizontal
  layout or highlighting.
- Parse-failed raw patches are capped and visibly marked when truncated.
- Expand-all skips unrenderable files and preserves collapsed large files.
- Highlighting prioritizes visible and nearby content and uses a bounded worker
  and result cache.
- Worker startup or highlighting failure preserves readable bounded content.
- A superseding generation cancels obsolete layout/highlight work.
- `requestMoreContent` is the semantic continuation seam for content omitted by
  native size policy. Acknowledged bridge batches are transport framing, not a
  renderer-owned data source or app-local streaming server.

Exact default numeric budgets are implementation-spike results, as allowed by
the architecture contract. They must be centralized, injectable in tests,
recorded in the implementation plan, and conservative on the shipping macOS
WebKit runtime. They are not user-facing configuration in `.04`.

## Focus, Selection, And Restore Hints

- WebKit receives keyboard focus only when its containing pane is focused.
- Selection is renderer-owned transient state and is reported as typed file,
  side, and line/range anchors.
- Copy resolves typed ranges against the normalized source model, and find
  searches that model before using `CodeView.scrollTo` to reveal a result.
  Neither feature queries Pierre's Shadow DOM or assumes offscreen lines are
  mounted.
- `.04` reports selection and focused-target changes but does not create
  composer chips or perform Git actions.
- Scroll, expansion, and focused-target hints may be reported to native code for
  best-effort persistence in `ChangesPaneRendererRestoreState`.
- Restore hints are not authoritative content and never include patch text.
- Refresh/replacement attempts to preserve valid hints by stable file/hunk IDs;
  invalid hints are discarded.

## Failure And Recovery

Structured failures include:

- missing or invalid renderer manifest;
- missing bundled entry or asset;
- incompatible bridge protocol;
- shell navigation/load failure;
- malformed or rejected native payload;
- malformed, unknown, subframe, or stale renderer event;
- renderer promise rejection;
- render or worker failure;
- WebKit content-process termination;
- denied external navigation;
- bounded-recovery exhaustion.

The containing pane remains open in a degraded state for renderer failures.
Retry recreates the renderer runtime and requests the current native document;
it does not reuse renderer-owned state as truth.

Diagnostics may include pane content ID, request ID, document ID, generation,
protocol version, render phase, size class, duration, recovery attempt, and
stable failure code. They must exclude patch text, source-line content,
selection text, full absolute repo paths, generated JavaScript, and raw bridge
bodies.

## Accessibility

- Use semantic regions, headings, buttons, status announcements, accessible
  names, visible keyboard focus, and non-color-only diff indicators.
- Do not expose native loading/degraded UI and an inactive renderer
  accessibility subtree simultaneously.
- Keep selection, copy, find, keyboard traversal, and focus restoration usable
  with virtualization.
- Ensure fallback metadata and explanations use the same semantic structure and
  keyboard behavior as the normal renderer.

Manual visual, keyboard, selection, scrolling, and focus acceptance remain
user-owned. Automated verification must not claim that acceptance.

## Testing And Verification

### Pure Contract Tests

Add SwiftPM tests for:

- diff document/file/hunk/line construction and Codable round trips;
- stable identifiers and source-neutral payload shape;
- bridge protocol version and envelope validation;
- capability defaults;
- malformed, unknown, subframe, stale-request, and stale-generation rejection;
- progress, fallback, and failure contracts;
- injected size-budget boundaries;
- diagnostics redaction.

### Diff Runtime Tests

Use injected WebKit/bridge factories where practical to prove:

- one handle per live pane content ID;
- lazy prepare and same-pane reuse;
- new generation supersedes old work;
- payload waits for a compatible readiness handshake;
- current payload is replayed once after bounded process recovery;
- hide/show and focus policy;
- move/detach does not recreate the runtime;
- close and reconcile remove handlers, delegates, workers, tasks, and web views;
- external navigation and subframe messages are denied;
- malformed and incompatible events degrade safely;
- no handler retain cycle survives release.

### Web Renderer Tests

Use deterministic component tests for:

- normal unified rendering;
- multiple files and hunks;
- addition, deletion, context, and no-newline lines;
- renamed, binary, generated, large, long-line, deletion-heavy, stale, and
  parse-failed fixtures;
- collapsed and explicit-load behavior;
- progress and failure announcements;
- selection, focused target, restore hints, and typed intent emission;
- disabled capabilities producing no mutation intent;
- keyboard focus, semantic labels, and non-color-only state indicators;
- full-document find and typed-range copy without Shadow DOM scraping;
- worker failure preserving bounded readable content;
- worker and highlight budget cleanup after replacement/release.

### App And Bundle Evidence

Use Xcode component/integration coverage where real WebKit or the app host is
required to prove:

- the built app loads the bundled entry without a server or network request;
- the bundle scheme loads the main frame, relative chunks, styles, Pierre
  worker, and required highlighting assets with correct MIME types;
- the ready handshake and structured fixture payload complete;
- a multi-batch fixture is ordered, acknowledged, cancellable, and does not
  monopolize the main thread;
- renderer progress and fallback are visible in the pane host;
- pane focus transfers before WebKit keyboard focus;
- detach, move, hide/show, close, restore, and process recovery follow the
  native pane lifecycle;
- a missing or invalid resource produces the degraded pane state;
- bundle inspection finds every manifest-declared resource in both app builds.

Implementation verification must include the focused web tests, SwiftPM tests,
Xcode checks required by the affected runtime level, debug app build, bundle
inspection, `git diff --check`, and repository-wide SwiftLint `file_length`.
Swift/Xcode test commands must disable code coverage and use the repository's
shared DerivedData workflows.

## Catalog Evidence Map

| Catalog criterion | Required evidence |
| --- | --- |
| Diff renderer loads from bundled app resources. | Deterministic committed bundle, scheme allowlist validation, build-bundle inspection, real WKWebView main/chunk/worker load without a server or network request, and explicit missing-resource degradation. |
| Renderer receives structured diff payloads. | Versioned native contracts, bounded acknowledged WebKit batches, web schema validation, cancellation evidence, and deterministic normal/malformed fixtures. |
| Large diff loading has visible progress or bounded fallback. | Injected budget tests, large/binary/generated/long-line/parse-failed fixtures, progress events/states, explicit load continuation, and bounded raw/metadata fallbacks. |
| Renderer lifecycle is owned by native pane host. | Pane-keyed runtime tests for lazy creation, reuse, focus, hide/show, move/detach, close, reconcile, recovery, teardown, and diagnostics. |

## Non-Goals Preserved For Downstream Tasks

- `git-changes.05`: live Changes-pane orchestration, repo diff acquisition and
  parsing, selected-file behavior, diff modes exposed in pane UI, file/hunk
  actions, stale-patch safety, and operation feedback.
- `git-changes.07`: commit-history and stash diff acquisition/workflows.
- `composer.05`: composer-owned chips created from local diff selections.
- `hardening.02`: shipping-scale threshold tuning and performance evidence on
  large repositories and diffs.
- Future work: branch/range diffs, PR diffs, remote Git/diffs, and line-level
  staging.

## External Reference Conclusions

- Apple documents
  [`WKURLSchemeHandler`](https://developer.apple.com/documentation/webkit/wkurlschemehandler)
  for app-provided resources,
  [structured async JavaScript arguments](https://developer.apple.com/documentation/webkit/wkwebview/callasyncjavascript%28_%3Aarguments%3Ain%3Acontentworld%3A%29),
  [reply-capable allowlisted messages](https://developer.apple.com/documentation/webkit/wkscriptmessagehandlerwithreply),
  and [content-process termination](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate%28_%3A%29).
  These APIs cover the host boundary, but publish no safe unbounded bridge
  payload size.
- [Vite's worker and asset guidance](https://vite.dev/guide/features.html#web-workers)
  supports emitted worker URLs, module workers, and relative production assets.
- [Pierre Diffs documentation](https://diffs.com/docs) confirms vanilla
  `CodeView`, virtualization, stable item IDs, incremental items, selection,
  annotations, scroll targeting, cleanup, and worker integration. The worker
  pool remains experimental; Ibudo uses it as the normal highlighting path but
  does not make it a correctness boundary.
- The [published npm package](https://www.npmjs.com/package/%40pierre/diffs)
  confirms stable version 1.2.12 and the Apache-2.0 license. Its separate export
  paths support the vanilla/worker boundary; bundle verification guards against
  pulling the React surface into production.
- Local Thelm proves the intended direct Svelte-to-vanilla-Pierre adapter,
  typed selection/gutter callbacks, bounded worker pool, and cleanup shape. Its
  Shadow DOM selection-text lookup is historical evidence to avoid, not an
  Ibudo contract.
- Local cmux validates a bundle-only custom scheme for Pierre chunks and worker
  assets, manifest-style allowlisting, main-frame validation, bounded process
  recovery, and cleanup. Its broader browser/session architecture is not copied.
- t3code validates bounded parsed-or-raw fallback and bounded worker/highlight
  pools. Its web application architecture does not replace Ibudo's native
  authority boundary.
- [`mise exec`](https://mise.jdx.dev/cli/exec.html) loads tool versions from
  `mise.toml`, providing the required frontend recipe boundary.

## Superseding Implementation Decision — Automatic Bounded Delivery (2026-07-19)

This later decision supersedes the earlier continuation, pagination,
`requestMoreContent`, and explicit load-control behavior for implementation.
The earlier text remains in this document as decision history, but it is not
the implementation contract.

- Native automatically delivers all renderable document content through
  bounded, ordered, acknowledged batches.
- Every file is initially collapsed. Pierre virtualization owns viewport
  rendering as files are expanded and scrolled into view.
- The renderer and native bridge do not implement `requestMoreContent`,
  continuation identifiers, continuation resolution, pagination, or a Load
  more control.
- Normal, large, and unrenderable classification remains. Hard transport and
  render safety bounds remain, and truly unrenderable data still uses bounded
  metadata or raw fallbacks.
- Caches, maps, queues, highlighting worker pools, and other retained resources
  remain explicitly bounded. Cancellation plus generation and release cleanup
  remain required.

This decision removes speculative content withholding. It does not remove
necessary bounds on transport, rendering, retained state, concurrency, or
lifecycle cleanup.

## Completion Boundary

`git-changes.04` is complete when the catalog evidence is recorded and the
reusable host can load a bundled Svelte/Pierre renderer, deliver deterministic
structured documents through bounded acknowledged batches, show progress or
bounded fallbacks, emit validated typed intents, survive pane lifecycle churn,
and tear down cleanly.

Completion does not require a live repository diff to appear in the Changes
pane. That end-to-end Git workflow is `git-changes.05`.
