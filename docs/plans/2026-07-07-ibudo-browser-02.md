# Ibudo Browser 02 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Build the first native WKWebView-backed browser pane for `browser.02` without adding the broader browser action family, ports-to-browser workflow, PR workflow, automation, downloads, history, bookmarks, or profile-management UI.

**Architecture:** Store durable browser intent as native pane context in `IbudoCore`/`IbudoPaneRuntime`, persist only safe URL/profile/title intent through the existing session payload path, and keep WKWebView lifetime in a new `IbudoBrowserRuntime` target. `IbudoAppShell` receives a browser renderer hook and stays WebKit-free; the app target wires the browser runtime, minimal `browser.open_url` route, address navigation, focus, restore, diagnostics, and pane-close cleanup.

**Tech Stack:** Swift 6, SwiftUI, AppKit, WebKit `WKWebView`, existing action registry, Bonsplit, existing session restore rows, SwiftPM tests, XcodeGen `project.yml`, Ibudo `just` recipes.

**Source Spec:** `docs/specs/2026-07-07-ibudo-browser-02-design.md`

---

## Repo Reconciliation

- Verified: catalog task `browser.02: Basic Browser Pane` is not started and depends on completed `browser.01` and `panes-layout.02`.
- Verified: catalog exit criteria are browser pane opens a URL, navigation updates URL/title metadata, pane close releases the web view, and browser focus does not retarget cwd-dependent panels.
- Verified: `browser.01` is accepted and defines browser policy while deferring WKWebView hosting, toolbar/actions, local-control exposure, automation, ports, PR workflow, and browser UI beyond the basic pane.
- Verified: `ports.01` is complete, but `browser.02` must not read local port snapshots, construct port URLs, or open detected ports.
- Verified: `PaneKind.browser` already exists in `IbudoCore/PaneContext/PaneContracts.swift` and is non-terminal-like.
- Verified: `PaneContentRecord` in `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift` currently has terminal, SSH, and file-preview context fields, but no `browserContext`.
- Verified: `PaneContentRecord.effectiveTitle` currently considers user title override, terminal title, SSH title, file-preview default title, and fallback title.
- Verified: `WorkspaceTabStore` already has pane creation, focus, replacement, close, lifecycle tracing, and file-preview creation patterns.
- Verified: `SessionPanePayloadV1` in `Ibudo/SessionPayloads.swift` has an empty reserved `browserContext` slot and typed `filePreviewContext`.
- Verified: `SessionRestorePlanner` currently restores terminal, SSH terminal, and file-preview panes; other pane kinds are pruned as unsupported.
- Verified: `PaneContentRenderer` currently has generic terminal-like rendering and `renderFilePreview`; browser panes fall back to a placeholder in `BonsplitWorkspaceTabSurface.renderContent`.
- Verified: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift` names future `IbudoBrowserRuntime`, but `Package.swift` and `project.yml` do not currently define an `IbudoBrowserRuntime` target.
- Verified: `ActionCategory` does not include browser, `ActionContextDeriver` does not add a browser-pane context, and `LocalControlActionAllowlist` does not allow browser actions.
- Verified: runtime assembly already wires file-preview runtime reconciliation, renderer injection, action handlers, session persistence scheduling, and pane close callbacks in `Ibudo/RuntimeLaunchBootstrap.swift` and `Ibudo/WorkspaceTabActionContextProjection.swift`.
- Verified: local command policy requires Swift/Xcode commands through the repo's `just` recipes when using Xcode, `-enableCodeCoverage NO`, shared DerivedData from `justfile`, serial Xcode tests, SwiftPM tests under `SwiftPMTests/<TargetName>SwiftPMTests/`, and no commits unless explicitly requested.

## Local Command Policy

- Do not commit unless the user explicitly requests it.
- Run all Swift, Xcode, `swift-format`, `swiftlint`, `xcodegen`, and Swift/Xcode-wrapping `just` commands according to the repo's outside-sandbox command policy.
- For SwiftPM-only contract tests, use focused `swift test --filter <suite-or-test>` commands.
- For Xcode/unit/component/integration tests, use `just focused-test <scheme> <test-selector>` or the existing `just` recipes so `-enableCodeCoverage NO`, serial testing, and shared DerivedData are preserved.
- After adding or moving files that affect Xcode target membership, update `project.yml` and run `just generate`.
- Do not place reusable build state in `/private/tmp`. Remove any disposable `/private/tmp/ibudo-*` artifacts if runtime smoke checks create them.
- Keep UI verification evidence concrete. For WebKit behavior, prefer a deterministic local static page or `https://example.com` plus trace evidence over code-only reasoning.

## File / Ownership Map

- Create: `IbudoCore/Browser/BrowserContracts.swift`
  Owns `BrowserProfileID`, `BrowserPaneContext`, bounded browser display/error metadata, title precedence helpers, and Codable/Sendable value contracts.
- Create: `IbudoCore/Browser/BrowserURLPolicy.swift`
  Owns top-level browser URL normalization, denial reasons, external-scheme classification, and diagnostic-safe URL attributes.
- Modify: `IbudoCore/PaneContext/PaneContracts.swift`
  Preserve `PaneKind.browser` as non-terminal-like.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
  Add `browserContext` to `PaneContentRecord` and include browser title/URL fallback in `effectiveTitle`.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
  Add browser pane creation and targeted context update/navigation seams. Preferred shape; adapt to existing store conventions.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/BrowserContractSwiftPMTests.swift`
  Proves profile ID, browser context, title precedence, URL policy, metadata bounds, and `PaneKind.browser` non-terminal behavior.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreBrowserSwiftPMTests.swift`
  Proves browser pane creation, focus, context updates, title fallback, close/focus behavior, and last-terminal-like preservation.
- Modify: `Ibudo/SessionPayloads.swift`
  Replace the empty reserved browser session context with a typed payload while preserving omitted/null legacy decode compatibility.
- Modify: `Ibudo/SessionSnapshotProjection.swift`
  Persist browser URL/profile/title intent and omit runtime/WebKit state.
- Modify: `Ibudo/SessionRestorePlanner.swift`
  Restore valid browser panes, represent recoverable browser restore failures when enough pane identity exists, and avoid converting browser panes to terminal/file-preview/default-profile panes.
- Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
  Proves browser snapshot payload shape and absence of runtime state.
- Test: `IbudoTests/SessionRestorePlannerTests.swift`
  Proves valid browser restore, invalid browser context handling, omitted/null legacy slot compatibility, and unrelated pane preservation.
- Create: `IbudoBrowserRuntime/`
  Owns WKWebView host, runtime handle, profile data-store lookup, navigation delegates, observers, metadata updates, URL load failures, stale update rejection, popup/external-scheme policy, and close release.
- Create: `SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests/`
  Proves runtime store, fake WebView factory behavior, metadata mirroring, close release, diagnostics, profile-data-store selection, and redaction without requiring broad app hosting.
- Modify: `Package.swift`
  Add `IbudoBrowserRuntime` product/target and SwiftPM test target if SwiftPM can compile the WebKit-backed runtime cleanly in this repo.
- Modify: `project.yml`
  Add `IbudoBrowserRuntime` static library target with AppKit/WebKit SDK dependencies, link it into `Ibudo`, `IbudoDebug`, and relevant test schemes.
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
  Promote or update the browser runtime boundary to reflect the real target and its allowed dependencies.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ModuleBoundaryDescriptorSwiftPMTests.swift`
  Proves browser runtime is documented as an active boundary and WebKit remains outside `IbudoAppShell`.
- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
  Add `renderBrowser` while keeping a placeholder default.
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
  Route `.browser` to `renderBrowser`, `.filePreview` to `renderFilePreview`, terminal-like panes to `render`, and unsupported panes to placeholders.
- Test: `IbudoTests/PaneContentRendererTests.swift`
  Proves browser no longer uses the non-terminal placeholder when a browser renderer is injected, and default placeholder behavior remains for unsupported panes.
- Create: `Ibudo/Browser/BrowserRuntimeStoreAdapter.swift`
  Preferred shape; adapt to existing runtime bootstrap style. Owns app-side reconciliation between workspace tabs, visible/focused panes, session updates, and `IbudoBrowserRuntime`.
- Create: `Ibudo/Browser/BrowserRuntimePaneBridge.swift`
  Preferred shape; adapt to existing SwiftUI bridge patterns. Owns the browser pane chrome, address field, validation display, title/loading indicator, and hosting of runtime-owned native WebKit content without importing WebKit into `IbudoAppShell`.
- Create: `Ibudo/Browser/BrowserExternalURLOpener.swift`
  Preferred shape if no typed external opener exists. Owns popup/external-scheme handoff through typed sources/dispositions without exposing `browser.open_externally`.
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
  Owns browser runtime construction, renderer injection, minimal open-url handler wiring, address navigation callbacks, session persistence scheduling, restore reconciliation, diagnostics, and close release.
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
  Preserve existing pane close/focus callbacks and invoke browser cleanup through the runtime-owned close path.
- Modify: `IbudoCommands/ActionDescriptor.swift`
  Add `ActionCategory.browser` only if needed for `browser.open_url`.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Register only `browser.open_url` for `browser.02`.
- Create: `IbudoCommands/Browser/BrowserActionHandlers.swift`
  Preferred shape; adapt to action handler conventions. Owns `browser.open_url` payload parsing and dispatch callback only.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BrowserActionSwiftPMTests.swift`
  Proves descriptor, payload schema, category, action availability, invalid payload failures, and absence from local-control allowlist.
- Test: `IbudoTests/RuntimeLaunchBootstrapBrowserTests.swift`
  Proves open URL creates/focuses a browser pane, address navigation updates context, browser focus preserves last terminal-like pane, composer target remains terminal/SSH, hidden restored panes defer runtime creation, close releases runtime, and diagnostics redact query/fragment data.
- Documentation closeout after implementation: `docs/specs/2026-07-07-ibudo-browser-02-completion.md` and `docs/specs/2026-06-02-ibudo-task-completion.md`
  Record implementation evidence and mark only `browser.02` complete after verification passes.

## Explicit Non-Goals

- Do not implement browser back, forward, reload, stop, copy URL, focus webview, focus address bar, open externally, open devtools, or browser action availability polish beyond the minimal `browser.open_url` creation route.
- Do not add browser local-control allowlist entries.
- Do not add DOM automation, screenshots, JavaScript eval, click/type/fill/wait APIs, cookies APIs, storage APIs, extension APIs, injected page scripts, or native JS bridges.
- Do not add downloads UI, bookmarks, history UI, tabs inside a browser pane, popup manager UI, custom permission prompts, credential UI, or custom TLS bypass UI.
- Do not implement port-to-browser flow, stale-port feedback, port URL construction, detected-port actions, or automatic opening of local ports.
- Do not implement PR/GitHub browser handoff, embedded PR review, or PR comment workflows.
- Do not implement terminal URL detection, file path opening, `file://` browsing, Quick Look previews, or file tree behavior.
- Do not implement remote loopback rewriting, SSH browser proxying, tunnels, or remote browser capability work.
- Do not add browser settings UI, named profile management UI, profile deletion/import/export, private profiles, or per-workspace/per-remote profiles.
- Do not import WebKit into `IbudoAppShell`, `IbudoCore`, `IbudoPaneRuntime`, `IbudoStorage`, `IbudoCommands`, `IbudoDiagnostics`, or `IbudoServices`.
- Do not persist cookies, local storage, IndexedDB, caches, HTTP auth state, WebKit back-forward history, scroll position, form state, DOM state, JavaScript state, downloads, permission decisions, popup state, loading progress, or WKWebView objects in session rows.

## Dangerous Or Externally Visible Operations

The browser runtime may load user-supplied `http`, `https`, and `about:blank` top-level URLs in WKWebView after policy normalization. It may hand off `mailto`, `tel`, app-external custom schemes, and popup/new-window requests to the typed external opener when the URL policy classifies them as external. It must not open denied schemes, local file paths, relative paths, malformed input, search terms, or Ibudo-internal schemes in WKWebView.

Preflight and refusal behavior:

- Normalize and classify every user/action top-level URL before creating or navigating a browser runtime handle.
- For invalid input, keep the existing pane open, do not load WKWebView, and store bounded validation feedback in browser pane context.
- For denied schemes, do not load WKWebView and do not invoke the external opener unless the policy classifies the scheme as explicitly external.
- For external handoff failure, keep the browser pane state unchanged except for bounded failure metadata and sanitized diagnostics.
- For unavailable named profiles, do not silently use `default`; keep a recoverable browser failure state and record `browser.profile_unavailable`.
- For pane close/removal, stop only the WKWebView owned by that pane, detach delegates/observers, release the handle, and leave WebKit website data intact.
- Do not delete profile data, clear cookies, reset stores, kill processes, modify ports, write migrations, or mutate external service state.

Evidence for safe failure:

- URL-policy tests must prove denied inputs do not produce loadable WKWebView requests.
- Runtime tests must prove invalid navigation keeps the pane alive and does not call the WebView load function.
- Diagnostics tests must prove query strings, fragments, headers, cookies, local storage, form contents, DOM text, screenshots, auth material, and full arbitrary URLs are absent.
- Close-release tests must prove the runtime handle is removed and the WebView/delegates/observers are released without clearing profile data.

## Observability Requirements

Add browser runtime trace events or spans for:

```text
browser.open
browser.navigate
browser.load_started
browser.load_committed
browser.load_finished
browser.load_failed
browser.metadata_updated
browser.restore_deferred
browser.restore_loaded
browser.runtime_released
browser.url_denied
browser.profile_unavailable
```

Allowed diagnostic attributes are pane ID, workspace tab ID, profile ID, URL scheme, URL host, normalized URL class, navigation/load result, diagnostic code, and duration. Activity Events are only for visible failures such as restore failure, unavailable profile, unsupported URL, or repeated WebKit load failure. Routine open/navigation success is trace-only.

## Task 1: Browser Core Contracts And URL Policy

**Goal:** `IbudoCore` exposes pure browser contracts and URL normalization/denial behavior without WebKit, AppKit, SwiftUI, storage, or command dependencies.

**Files / Ownership:**

- Create: `IbudoCore/Browser/BrowserContracts.swift`
- Create: `IbudoCore/Browser/BrowserURLPolicy.swift`
- Modify: `IbudoCore/PaneContext/PaneContracts.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/BrowserContractSwiftPMTests.swift`

**Contract Delta:**

- Add `BrowserProfileID` with a stable `default` value, Codable behavior, Hashable/Sendable conformance, and validation that rejects empty or unbounded profile IDs.
- Add `BrowserPaneContext` with durable URL/profile/title intent and bounded runtime metadata:
  - `currentURL`
  - `profileID`
  - `title`
  - `lastCommittedURL`
  - `isLoading`
  - `estimatedProgress`
  - `canGoBack`
  - `canGoForward`
  - `lastError`
- Add browser title precedence helper behavior: user title override remains outside the context and wins, then page title, URL host, URL string, and fallback pane title.
- Add URL normalization policy for the spec table:
  - syntactically valid `https://...` and `http://...` load as entered.
  - `about:blank` loads only as the empty/new pane state.
  - loopback host input with optional port normalizes to `http://...`.
  - host-like input with a dot and no scheme normalizes to `https://...`.
  - relative paths, absolute local paths, `file://`, malformed input, and search terms are denied.
  - `javascript:`, `data:`, `blob:`, and Ibudo-internal schemes are denied.
  - `mailto:`, `tel:`, and app-external custom schemes are classified as external handoff, not embedded loads.
- Add diagnostic-safe URL attributes that include scheme, host, and URL class but never query strings or fragments.
- Preserve `PaneKind.browser.isTerminalLike == false`.

**Required Evidence:**

- Before implementation, add focused SwiftPM tests that fail because browser contracts and URL policy do not exist.
- After implementation:

```sh
swift test --filter IbudoCoreSwiftPMTests/BrowserContractSwiftPMTests
```

- Expected passing evidence: tests prove Codable round trips, default profile ID, title precedence, URL normalization, denied URL classes, external handoff classification, diagnostic redaction, bounded metadata, and browser non-terminal behavior.

**Implementation Guidance:**

- Follow pure value-contract style from existing `IbudoCore` terminal, file-preview, composer, and ports contracts.
- Use `URLComponents` or Foundation URL parsing for structured URL handling; avoid ad hoc string-only parsing except for pre-URL host-like classification.
- Keep URL policy about user/action main-frame navigation only. Do not attempt to police WebKit subresources here.

**Allowed Freedom:**

- Split the browser contracts into smaller files under `IbudoCore/Browser/` if tests remain readable.
- Represent URL policy results as enums or structs as long as tests prove allowed/denied/external classes and sanitized attributes.

**Do Not Change:**

- Do not add WebKit, AppKit, SwiftUI, storage, commands, diagnostics runtime, local-control, ports, or Git dependencies to `IbudoCore`.
- Do not add search-engine fallback or remote loopback inference.

**Replan If:**

- Foundation URL parsing cannot distinguish the required input classes without fragile broad string heuristics.
- The contract cannot represent recoverable validation/profile failures without leaking WebKit concerns into `IbudoCore`.

## Task 2: Browser Pane Model And Workspace Semantics

**Goal:** Workspace panes can hold browser context, create/focus/navigate browser panes through native pane state, and preserve terminal-like routing semantics.

**Files / Ownership:**

- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabStore.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreBrowserSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests+Composer.swift`
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests.swift`

**Contract Delta:**

- Add optional `browserContext` to `PaneContentRecord`.
- A `.browser` pane must populate only `browserContext`; terminal, SSH, file-preview, changes, and captured-panel contexts stay nil.
- `PaneContentRecord.effectiveTitle` must resolve browser titles as `titleOverride`, page title, URL host, URL string, fallback title without changing terminal, SSH, or file-preview behavior.
- Add a store-level creation result for browser panes. Preferred shape; adapt to existing result enum conventions:
  - created pane ID
  - focused existing targeted pane ID
  - tab not found
  - invalid context
  - layout rejected
- Add browser pane creation that appends to the selected split slot and focuses it.
- Add targeted browser context update/navigation mutation for an existing browser pane.
- Focusing a browser pane updates selected pane/focus history but does not update `lastFocusedTerminalLikePaneContentID`.
- Browser pane close follows existing pane lifecycle and focus fallback behavior.

**Required Evidence:**

- Before implementation, add tests that fail because `PaneContentRecord` has no browser context and browser panes cannot be created/updated through `WorkspaceTabStore`.
- Name the new browser suite `WorkspaceTabStoreBrowserSwiftPMTests` so SwiftPM filters can target it directly.
- After implementation:

```sh
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreBrowserSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests
```

- Expected passing evidence: browser creation appends/focuses, targeted browser navigation mutates only browser context, title fallback works, close records browser lifecycle, last terminal-like focus remains unchanged, and composer target remains terminal/SSH-only.

**Implementation Guidance:**

- Follow `createOrFocusLocalFilePreviewPane`, `reserveLocalFilePreviewPaneContent`, and `createSSHTerminalPane` patterns for layout application and result modeling.
- Prefer a `reserveBrowserPaneContent` seam so active Bonsplit surfaces can append browser panes consistently with SSH and file-preview panes.
- Keep address-navigation mutation separate from runtime loading; store owns native intent, runtime owns WKWebView.

**Allowed Freedom:**

- Implement creation as create-only unless explicit targeted pane input is provided; duplicate URL reuse is not required by the spec.
- Add helper methods for finding browser panes if it keeps command/runtime wiring small.

**Do Not Change:**

- Do not retarget Files, Git, ports, snippets, composer, terminal context resolver, or cwd-dependent panels from browser focus.
- Do not make browser a terminal-like pane.
- Do not add browser back/forward/reload/copy/open-external action state here beyond storing metadata fields needed by later tasks.

**Replan If:**

- Existing `WorkspaceTabStore` focus/lifecycle invariants cannot support browser create/focus without changing shared pane semantics.

## Task 3: Browser Session Payload And Restore

**Goal:** Session snapshots persist browser intent and restore browser panes without persisting or recreating WebKit runtime state blindly.

**Files / Ownership:**

- Modify: `Ibudo/SessionPayloads.swift`
- Modify: `Ibudo/SessionSnapshotProjection.swift`
- Modify: `Ibudo/SessionRestorePlanner.swift`
- Test: `IbudoTests/SessionSnapshotProjectionTests.swift`
- Test: `IbudoTests/SessionRestorePlannerTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`

**Contract Delta:**

- Replace `SessionPanePayloadV1.browserContext: EmptySessionPaneContextPayloadV1?` with a typed browser payload while preserving successful decode of older omitted or `null` `browserContext` slots.
- Persist for browser panes:
  - pane kind `.browser`
  - `currentURL`
  - `profileID`
  - optional bounded `title`
  - optional bounded `lastCommittedURL`
- Do not persist WKWebView, WKWebViewConfiguration, delegates, observers, WebKit navigation history, progress as restore authority, scroll/form/DOM/JavaScript/download/permission/popup state, cookies, local storage, IndexedDB, cache, or HTTP auth state.
- Restore valid browser pane payloads into `.browser` `PaneContentRecord`s with `BrowserPaneContext`.
- Restore invalid, malformed, unsupported, or missing browser context as a visible recoverable browser failure when enough pane identity exists; otherwise prune through existing restore diagnostics.
- Do not silently convert a browser pane to a terminal, file preview, or `default` profile when saved browser state is invalid or unavailable.
- Hidden restored browser panes remain native records only; WebKit creation is handled by runtime reconciliation in later tasks.

**Required Evidence:**

- Before implementation, add tests that fail because browser payload decode is empty/unsupported and restore prunes browser panes.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionRestorePlannerTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
```

- Expected passing evidence: browser payload shape contains only safe intent, omitted/null legacy slots still decode, valid browser panes restore, invalid browser context produces recoverable failure or documented prune diagnostics, and unrelated panes/layouts survive restore.

**Implementation Guidance:**

- Keep payload version at `1` unless an existing migration/versioning rule requires a new version.
- Follow file-preview payload sanitization patterns for bounded display strings.
- Keep restore planner warnings explicit and stable enough for tests.

**Allowed Freedom:**

- The recoverable failure representation may live in `BrowserPaneContext.lastError` or a small browser restore status enum if tests prove visible failure state and unchanged pane identity.

**Do Not Change:**

- Do not create new storage tables or migrations.
- Do not reset, delete, import, or export browser profile data.
- Do not instantiate WKWebView from the restore planner.

**Replan If:**

- The current session payload compatibility strategy cannot accept typed browser payloads and older null/omitted slots without a broader payload versioning change.

## Task 4: Browser Runtime Target And WebKit Lifecycle

**Goal:** `IbudoBrowserRuntime` owns WKWebView profile, navigation, observation, diagnostics, and release lifecycle independent of SwiftUI view churn.

**Files / Ownership:**

- Create: `IbudoBrowserRuntime/BrowserRuntimeStore.swift`
- Create: `IbudoBrowserRuntime/BrowserRuntimeHandle.swift`
- Create: `IbudoBrowserRuntime/BrowserProfileDataStoreProvider.swift`
- Create: `IbudoBrowserRuntime/BrowserNavigationCoordinator.swift`
- Create: `IbudoBrowserRuntime/BrowserRuntimeDiagnostics.swift`
- Create: `IbudoBrowserRuntime/BrowserExternalNavigationPolicy.swift`
- Create: `SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests/BrowserRuntimeStoreSwiftPMTests.swift`
- Create: `SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests/BrowserRuntimeDiagnosticsSwiftPMTests.swift`
- Modify: `Package.swift`
- Modify: `project.yml`
- Modify: `IbudoCore/ModuleBoundaries/ModuleBoundaryDescriptors.swift`
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/ModuleBoundaryDescriptorSwiftPMTests.swift`

**Contract Delta:**

- Add `IbudoBrowserRuntime` as a real module/target.
- `IbudoBrowserRuntime` may import `IbudoCore`, `IbudoDiagnostics`, AppKit, and WebKit.
- `IbudoBrowserRuntime` must not import `SwiftUI`, `IbudoAppShell`, `IbudoCommands`, `IbudoStorage`, `IbudoPaneRuntime`, `IbudoServices`, SQLite, libghostty, ports, Git, SSH terminal runtime, or terminal runtime.
- `BrowserRuntimeStore` is keyed by `PaneContentID`.
- Create handles only when the app explicitly requests visible/focused browser runtime creation or a test requests eager loading.
- Reuse handles while the pane remains alive across Bonsplit tab switches, pane moves, and SwiftUI view updates.
- Do not reuse a WKWebView across different `profileID` values.
- Stop loading, detach delegates/observers, and release WKWebView when pane content closes or disappears from all workspace tabs.
- Mirror main-frame URL, title, loading state, estimated progress, can-go-back, can-go-forward, and bounded errors into native context update events.
- Reject stale updates using pane ID/profile/navigation generation.
- Deny scripted popups. Route `target=_blank`, new-window requests, and external schemes through the typed external opener unless declined.
- Deny or WebKit-default-deny camera, microphone, geolocation, notification, file-picker, and other permissions.
- Install no native JavaScript bridge.

**Required Evidence:**

- Before implementation, add runtime tests using fake WebView/profile/opening seams that fail because the target and runtime store do not exist.
- After implementation:

```sh
swift test --filter IbudoBrowserRuntimeSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests/ModuleBoundariesSwiftPMTests
just generate
```

- Expected passing evidence: fake WebView tests prove lazy creation, handle reuse, profile mismatch replacement/failure, load requests, metadata mirroring, stale update rejection, popup/external handoff policy, permission denial/default-denial behavior, close release, and diagnostic redaction.
- Defer `RuntimeLaunchBootstrapBrowserTests` until Tasks 6 and 7, after app bootstrap, renderer injection, and `browser.open_url` wiring exist.

**Implementation Guidance:**

- Prefer a small WebView factory protocol for tests so most lifecycle behavior can be proven without a real WKWebView.
- Use `WKWebsiteDataStore.default()` for the `default` profile if no durable named-profile data-store API is available in the current SDK.
- If named profile storage cannot be implemented with public WebKit APIs available to the target, make non-default profile IDs recoverable `profile_unavailable` failures and document the SDK limitation in completion evidence. Do not silently fall back to `default`.
- Use main-actor confinement for WKWebView ownership unless current WebKit APIs require a narrower threading rule.

**Allowed Freedom:**

- Split runtime files differently if the boundaries remain clear.
- Use spans, events, or a small diagnostics wrapper as long as required trace names and redaction are testable.

**Do Not Change:**

- Do not import WebKit into any non-browser-runtime module.
- Do not persist WebKit state.
- Do not implement browser toolbar action handlers.
- Do not expose browser local-control operations.

**Replan If:**

- SwiftPM cannot compile or test a WebKit-backed target in this repo. In that case, keep `IbudoBrowserRuntime` in Xcode only, move pure contracts to SwiftPM-testable seams, and adjust verification to Xcode-focused component/integration tests.
- Public WebKit APIs in the configured macOS SDK cannot support the required profile data-store behavior for non-default profiles.

## Task 5: Browser Renderer And Pane UI

**Goal:** Browser panes render real browser chrome and runtime-owned native web content through an injected renderer while `IbudoAppShell` remains WebKit-free.

**Files / Ownership:**

- Modify: `IbudoAppShell/AppChrome/PaneContentRenderer.swift`
- Modify: `IbudoAppShell/AppChrome/BonsplitWorkspaceTabSurface.swift`
- Create: `Ibudo/Browser/BrowserRuntimePaneBridge.swift`
- Create: `Ibudo/Browser/BrowserPaneViewModel.swift`
- Test: `IbudoTests/PaneContentRendererTests.swift`
- Optional test: app bridge/view-model tests for `BrowserRuntimePaneBridge` or `BrowserPaneViewModel`, only if they use direct callbacks and do not require runtime bootstrap or `browser.open_url` wiring.

**Contract Delta:**

- Add `renderBrowser` to `PaneContentRenderer`.
- `BonsplitWorkspaceTabSurface.renderContent` routes:
  - terminal-like panes to `render`
  - `.filePreview` to `renderFilePreview`
  - `.browser` to `renderBrowser`
  - other unsupported panes to placeholder
- Default/placeholder renderer remains available for tests and unsupported panes.
- Browser pane UI includes a compact address field, loading indicator, page title or URL title fallback, and validation/error state.
- Browser pane UI does not include back, forward, reload, stop, copy URL, focus webview, focus address bar, open externally, devtools, downloads, history, bookmark, tab, popup, or permission controls.
- Address field navigation calls the same URL policy as `browser.open_url`.
- Invalid address input keeps the pane open, does not load WKWebView, and displays bounded validation feedback.
- Browser runtime native view is hosted without moving WKWebView ownership into SwiftUI view identity.

**Required Evidence:**

- Before implementation, update renderer tests so browser no longer expects placeholder output when a browser renderer is injected.
- After implementation:

```sh
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
```

- Expected passing evidence: renderer tests prove browser route uses `renderBrowser`, file-preview and terminal routes are unchanged, unsupported panes still use placeholders, and any added bridge/view-model tests prove address validation plus direct navigation callbacks without bootstrap/open-url wiring or prohibited toolbar controls.

**Implementation Guidance:**

- Follow file-preview bridge injection style, but keep browser runtime ownership in `IbudoBrowserRuntime`.
- If a SwiftUI `NSViewRepresentable` or view bridge is needed, place it in the app target or another SwiftUI-capable app-side boundary. `IbudoBrowserRuntime` exposes AppKit/WebKit-owned `NSView`/handle APIs and still must not import SwiftUI.
- Keep `IbudoAppShell` WebKit-free by injecting the bridge through the renderer boundary rather than importing browser runtime WebKit types there.
- Use fixed compact dimensions for the address/header region so title/loading/validation text cannot resize the pane unpredictably.

**Allowed Freedom:**

- The app target may own the full browser pane view if that is the smallest way to keep `IbudoAppShell` WebKit-free.
- The address field may be simple text entry in `.02`; rich keyboard shortcut remapping remains deferred.

**Do Not Change:**

- Do not add browser action toolbar buttons that belong to `browser.03`.
- Do not add marketing/landing UI or explanatory feature text inside the app.
- Do not alter file-preview, terminal, or placeholder rendering outside the route needed for browser panes.

**Replan If:**

- SwiftUI/AppKit focus handling cannot host the runtime-owned WKWebView without leaking WebKit into `IbudoAppShell` or recreating WKWebView on ordinary view refresh.

## Task 6: Minimal `browser.open_url` Route And Address Navigation

**Goal:** Users and tests can open a URL in a browser pane through the minimal creation route, and existing browser panes can navigate from the in-pane address field.

**Files / Ownership:**

- Create: `IbudoCommands/Browser/BrowserActionHandlers.swift`
- Modify: `IbudoCommands/BuiltInActions.swift`
- Modify: `IbudoCommands/ActionDescriptor.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BrowserActionSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Create or modify: `Ibudo/Browser/BrowserOpenURLRuntimeActions.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapBrowserTests.swift`

**Contract Delta:**

- Register only `browser.open_url` for `browser.02`.
- `browser.open_url` context is workspace-tab scoped.
- `browser.02` must expose at least one product-facing entry point that can collect URL input: either an existing command/menu/palette route with URL payload collection or a small app-owned `Open Browser...` prompt/sheet.
- Required payload field:
  - `url` string
- Optional payload fields are allowed only if implemented with existing stable IDs:
  - `workspace_tab_id` string
  - `pane_id` string
  - `profile_id` string
- `browser.open_url` requires a selected or explicit valid workspace tab.
- Valid URL input is normalized through `BrowserURLPolicy` before creating or navigating a browser pane.
- Without explicit target pane, create a new browser pane in the selected split slot and focus it.
- With an explicit target browser pane, navigate that pane instead of creating a duplicate.
- With an explicit target non-browser pane, reject with a visible/action diagnostic and leave state unchanged.
- If an active Bonsplit surface exists for the tab, append through the surface so layout and keyboard focus stay synchronized. If no surface exists, use `WorkspaceTabStore` creation paths.
- Address-field navigation mutates the existing browser pane context and requests runtime load through the same URL policy.
- Invalid `browser.open_url` input must not create a pane.
- Invalid address-field input must keep the pane open and update bounded validation feedback.
- `browser.open_url` is not added to local-control allowlist.

**Required Evidence:**

- Before implementation, add command tests that fail because `browser.open_url` is unknown.
- After implementation:

```sh
swift test --filter IbudoCommandsSwiftPMTests/BrowserActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
```

- Expected passing evidence: descriptor and payload schema are stable, invalid payloads fail, local-control rejects `browser.open_url`, valid open creates/focuses a browser pane, targeted navigation updates the existing browser pane, invalid URL input leaves pane state unchanged, and no other `browser.*` action is registered.
- Product acceptance evidence must show the first browser pane can be opened from the app UI with user-entered URL input; payload-only `browser.open_url` dispatch is not sufficient.

**Implementation Guidance:**

- Follow file-preview action handler shape for payload parsing and app-side runtime callbacks.
- Keep command-palette/menu exposure minimal. If existing palette rows cannot supply a URL payload, implement an app-owned "Open Browser..." URL prompt only for `browser.open_url`; do not add the rest of the browser action family.
- Dispatch address-field navigation directly through app/runtime callbacks. `browser.02` must not register or expose a `browser.navigate` command/action; the `browser.navigate` diagnostic trace/event name remains allowed.

**Allowed Freedom:**

- The visible URL prompt can be a small app-owned sheet, alert, or existing prompt mechanism if one already exists.
- The action title can be `Open Browser...` or `Open URL in Browser` if tests lock the final label.

**Do Not Change:**

- Do not register `browser.navigate`, `browser.back`, `browser.forward`, `browser.reload`, `browser.stop`, `browser.copy_url`, `browser.focus_webview`, `browser.focus_address_bar`, `browser.open_externally`, or `browser.open_devtools`.
- Do not expose any browser action through local control.
- Do not use port facts, PR URLs, terminal-detected URLs, or file paths as browser input sources.

**Replan If:**

- No usable product-facing URL entry point can be implemented without broader prompt framework work. In that case, treat the missing first-pane entry point as a `browser.02` blocker/replan item, not a documentation-only gap.

## Task 7: Runtime Restore, Focus, Diagnostics, And Close Release

**Goal:** Browser runtime creation is lazy, visible/focused panes load, hidden restored panes defer WebKit, focus does not retarget cwd-dependent panels, diagnostics are sanitized, and pane close releases WKWebView.

**Files / Ownership:**

- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Create or modify: `Ibudo/Browser/BrowserRuntimeStoreAdapter.swift`
- Create or modify: `Ibudo/Browser/BrowserRuntimePaneBridge.swift`
- Create or modify: `Ibudo/Browser/BrowserExternalURLOpener.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapBrowserTests.swift`
- Test: `IbudoTests/RuntimeLaunchBootstrapSessionRestoreTests.swift`
- Test: `SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests/BrowserRuntimeDiagnosticsSwiftPMTests.swift`

**Contract Delta:**

- Runtime bootstrap creates and retains `BrowserRuntimeStore`.
- Runtime bootstrap injects `renderBrowser` into the app shell renderer.
- Visible or focused browser panes request runtime handles and load their current URL.
- Hidden restored browser panes keep native `BrowserPaneContext` and do not instantiate WKWebView until visible or focused.
- Browser metadata updates replace only the matching pane's `browserContext`; stale updates are ignored and traced.
- Browser context updates schedule session persistence for URL/title/profile intent.
- Browser focus claims selected/keyboard pane ownership as appropriate but leaves `lastFocusedTerminalLikePaneContentID` unchanged.
- Composer, Files, Git, and cwd-dependent panels keep using last terminal-like context after browser focus.
- Browser close and workspace/tab deletion release runtime handles through explicit close callback and reconciliation of live pane IDs.
- Runtime release records `browser.runtime_released`.
- Load failures, denied URLs, restore failures, profile unavailability, and external opener failures are visible recoverable failures with sanitized traces.

**Required Evidence:**

- Before implementation, add bootstrap tests that fail because browser runtime store, renderer injection, restore deferral, and close release do not exist.
- After implementation:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
swift test --filter IbudoBrowserRuntimeSwiftPMTests/BrowserRuntimeDiagnosticsSwiftPMTests
```

- Runtime/manual smoke evidence after automated checks:

```sh
just build-debug-app
```

- Then launch the debug app, open a browser pane for `https://example.com`, exercise a deterministic `http://localhost:<port>/...` static page or equivalent loopback HTTP URL through Open Browser and address-field navigation, type in loaded browser content where the page allows it, type in the address field, use pane focus shortcuts, use representative host-reserved global/menu shortcuts, focus browser then Files/Git/composer surfaces, close the browser pane, relaunch with saved browser panes, and inspect trace output.
- Expected smoke evidence: WKWebView loads HTTPS and loopback HTTP URLs, URL/title metadata update, browser typing and address-field typing do not conflict with pane focus shortcuts or host-reserved global/menu shortcuts in the basic flow, cwd-dependent context remains anchored to the prior terminal-like pane, browser close emits `browser.runtime_released`, visible restored panes load, and hidden restored panes defer runtime creation until visible/focused.

**Implementation Guidance:**

- Reconcile browser runtimes after session restore, workspace/tab projection refresh, pane close, and browser context mutations.
- Use the existing file-preview reconciliation pattern as a reference, but account for visible/focused laziness and WKWebView lifetime.
- Keep diagnostic attributes limited to IDs, profile ID, scheme, host, URL class, result, diagnostic code, and duration.

**Allowed Freedom:**

- If real WKWebView automated testing is unreliable in component tests, keep lifecycle logic covered by fake runtime tests and capture real WKWebView behavior as manual or integration-test smoke evidence.

**Do Not Change:**

- Do not make browser focus retarget terminal context, composer target, Files, Git, ports, or snippets.
- Do not persist runtime state.
- Do not clear website data on close or restore.
- Do not broaden local-control or browser action availability.

**Replan If:**

- Bonsplit visibility or content lifecycle does not provide enough signal to distinguish visible/focused browser panes from hidden restored panes.
- WKWebView focus swallows host-reserved global shortcuts in basic flows and cannot be fixed without implementing `browser.03`-level shortcut handling.

## Task 8: Documentation Closeout And Scope Guard

**Goal:** Record completion evidence for `browser.02` and prove excluded work was not implemented.

**Files / Ownership:**

- Create: `docs/specs/2026-07-07-ibudo-browser-02-completion.md`
- Modify: `docs/specs/2026-06-02-ibudo-task-completion.md`

**Contract Delta:**

- Completion doc records implemented files, tests, runtime/manual evidence, accepted limitations, and direct acceptance mapping.
- Task completion tracker marks only `browser.02` complete.
- Scope guard scans prove deferred browser, ports, PR, automation, downloads, history, bookmarks, local-control, and remote browser work remain absent from production/test/config paths except where tests assert absence.
- Scope guards must forbid `browser.navigate` command/action registration, descriptor, handler, menu, or palette exposure. `browser.navigate` diagnostic trace/event names are required and allowed.

**Required Evidence:**

- After implementation and verification:

```sh
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-07-ibudo-browser-02-completion.md
rg -n "browser\\.(back|forward|reload|stop|copy_url|focus_webview|focus_address_bar|open_externally|open_devtools)" Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoBrowserRuntime SwiftPMTests IbudoTests project.yml
rg -n "(register|descriptor|BuiltInAction|ActionDescriptor|Command|handler|menu|palette).*browser\\.navigate|browser\\.navigate.*(register|descriptor|BuiltInAction|ActionDescriptor|Command|handler|menu|palette)" Ibudo IbudoCommands IbudoAppShell SwiftPMTests IbudoTests project.yml
rg -n "evaluateJavaScript|takeSnapshot|download|bookmark|history|ports?\\..*browser|browser.*ports?|pull request|github.*browser|remote.*browser|local-control.*browser" Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoBrowserRuntime SwiftPMTests IbudoTests project.yml
! rg -n "browser\\.open_url" IbudoCommands/LocalControl/LocalControlAllowlist.swift
```

- Expected evidence: whitespace checks pass; source scans either return no matches or only expected tests that assert excluded work is absent; the `browser.navigate` scan returns no command/action registration or exposure matches while allowing required diagnostic traces; the local-control allowlist scan returns no production allowlist entry for `browser.open_url`.

**Implementation Guidance:**

- Keep completion evidence factual: commands, outcomes, trace names, and runtime smoke observations.
- If a scope scan finds an expected match in a test file, explain the test assertion in the completion doc rather than weakening the scan.

**Allowed Freedom:**

- Add a narrower scope scan if a broad pattern has unavoidable false positives, but keep scans scoped to production, test, and configuration paths rather than docs/specs.

**Do Not Change:**

- Do not mark `browser.03`, `browser.04`, `ports.02`, or `git-changes.09` complete.
- Do not add assistant attribution or PR/commit metadata to docs.

**Replan If:**

- Verification shows acceptance-critical behavior requires a downstream task feature that the spec explicitly excludes.

## Final Verification

Run acceptance-critical checks after all implementation tasks:

```sh
swift test --filter IbudoCoreSwiftPMTests/BrowserContractSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreBrowserSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabStoreSwiftPMTests
swift test --filter IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/BrowserActionSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests
swift test --filter IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests
swift test --filter IbudoBrowserRuntimeSwiftPMTests
swift test --filter IbudoCoreSwiftPMTests/ModuleBoundariesSwiftPMTests
just focused-test IbudoUnitTests IbudoUnitTests/PaneContentRendererTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionSnapshotProjectionTests
just focused-test IbudoComponentTests IbudoComponentTests/SessionRestorePlannerTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just build-debug-app
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-07-ibudo-browser-02-completion.md
```

Manual/runtime smoke evidence:

- Open Browser with `https://example.com` and verify WKWebView loads.
- Exercise a deterministic `http://localhost:<port>/...` static page or equivalent loopback HTTP URL through Open Browser and address-field navigation, then verify WKWebView loads and URL normalization/load behavior is captured.
- Navigate from the address field and verify URL and title metadata update.
- Type in loaded browser content where the page allows it, type in the address field, use pane focus shortcuts, and use representative host-reserved global/menu shortcuts; verify the basic flow has no keyboard/focus conflicts.
- Focus browser, then Files/Git/composer surfaces, and verify cwd-dependent context remains anchored to the prior terminal-like pane.
- Close the browser pane and verify `browser.runtime_released`.
- Relaunch with saved browser panes and verify visible panes load while hidden panes defer WKWebView creation until visible/focused.

Scope-guard scans:

```sh
rg -n "browser\\.(back|forward|reload|stop|copy_url|focus_webview|focus_address_bar|open_externally|open_devtools)" Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoBrowserRuntime SwiftPMTests IbudoTests project.yml
rg -n "(register|descriptor|BuiltInAction|ActionDescriptor|Command|handler|menu|palette).*browser\\.navigate|browser\\.navigate.*(register|descriptor|BuiltInAction|ActionDescriptor|Command|handler|menu|palette)" Ibudo IbudoCommands IbudoAppShell SwiftPMTests IbudoTests project.yml
rg -n "evaluateJavaScript|takeSnapshot|download|bookmark|history|ports?\\..*browser|browser.*ports?|pull request|github.*browser|remote.*browser|local-control.*browser" Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoBrowserRuntime SwiftPMTests IbudoTests project.yml
! rg -n "browser\\.open_url" IbudoCommands/LocalControl/LocalControlAllowlist.swift
```

Completion requires all catalog exit criteria to have evidence:

- Browser pane opens a URL through `browser.open_url` and the address field.
- Navigation updates URL and title metadata.
- Pane close releases the WKWebView/runtime handle.
- Browser pane focus does not retarget cwd-dependent panels or composer.
- Browser typing, address-field typing, pane focus shortcuts, and host-reserved global/menu shortcuts do not conflict in the basic flow.
- HTTPS and deterministic loopback HTTP URLs load through Open Browser and address-field navigation.
- Session snapshot/restore preserves browser URL/profile/title intent and excludes WebKit runtime state.
- Diagnostics contain required browser events and no full URLs, query strings, fragments, cookies, headers, bodies, DOM text, screenshots, auth material, or local storage.
