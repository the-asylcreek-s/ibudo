# Ibudo Browser 03 Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Make the existing browser pane operable through registry-owned back, forward, reload, open URL, copy URL, WebView focus, address-bar focus, and external-open actions across browser chrome and Ibudo's shared command surfaces.

**Architecture:** Extend the existing browser command family, runtime handle, renderer bridge, typed external opener, and focus coordinator. Every entry point emits an `ActionRequest`; one app-runtime handler family re-resolves an explicit or captured stable browser pane before evaluating or dispatching the action, while WebKit remains authoritative for live history and loading state.

**Tech Stack:** Swift 6, SwiftPM, Swift Testing, XCTest, AppKit, SwiftUI, WebKit, XcodeGen, Ibudo action registry/dispatcher, runtime tracing, and `just`.

**Source Spec:** `docs/specs/2026-07-20-ibudo-browser-03-design.md`

---

## Constraints

- Do not commit unless explicitly requested.
- Keep the implementation within `browser.03: Browser Pane Actions` and the source specification's accepted behavior.
- Route through completed `browser.01`, `browser.02`, the browser search-engine follow-up, and `panes-layout.04`; do not replace their URL policy, navigation-input resolver, WebView store, pane identity, focus, dispatcher, Root Search, native-menu, or persistence ownership.
- Keep `browser.open_url` workspace-tab scoped. The other seven actions are browser-pane scoped and accept optional `pane_id` and `workspace_tab_id` strings.
- Resolve pane-scoped targets only from a valid explicit pane ID or the captured browser `keyboardOwnerPane`. Never fall back to selected pane, delivery target, last terminal-like pane, or another browser pane.
- Browser chrome, address submission, shortcuts, Root Search, and native menu must all use the registry and dispatcher. No control may call WebKit, `NSPasteboard`, `NSWorkspace`, or pane state directly.
- Keep the browser local-control allowlist empty. Do not register deferred browser automation or a `browser.navigate` replacement action.
- Preserve the current search/URL resolver as the only raw address-input boundary and the typed external opener as the only external handoff boundary. Its request must carry the Browser.01 typed source identity as well as URL and disposition.
- Preserve `browser.01` external-handoff evidence: every accepted or declined `browser.open_externally` attempt records source, explicit system-browser disposition, scheme, host, and result without a full URL, query, or fragment.
- Keep WebKit back-forward history, loading state, and navigation capabilities transient. Add no schema or durable browser field.
- Successful copy, focus, and external-open actions must not schedule session writes. Normal WebKit metadata remains responsible for URL/title persistence after back, forward, reload, or targeted open URL.
- Preserve terminal/composer routing and the last terminal-like target when browser focus changes.
- The user owns final interactive acceptance. Automated tests, a build, traces, or Computer Use evidence do not replace that signoff.
- Run every Swift, SwiftLint, XcodeGen, Xcode, and Swift/Xcode-wrapping `just` command according to the repository's outside-sandbox policy. Xcode tests must use the shared DerivedData path, serial workers, and `-enableCodeCoverage NO` through existing `just` recipes.
- Before completion, run repository-wide `swiftlint lint --no-cache --only-rule file_length` and require exit status 0. Do not suppress or relax the rule; split only along cohesive ownership or test-suite boundaries.
- New files under existing SwiftPM source/test directories are target-discovered. Because this plan adds app and component-test files, run `just generate`; update `project.yml` only to exclude `RuntimeLaunchBootstrapBrowserTests+Actions.swift` from the wildcard `IbudoUnitTests` membership and include it explicitly in `IbudoComponentTests`.
- Proposed private type, helper, and test names below are preferred shapes. Adapt them to existing conventions without changing action IDs, targeting, availability, side effects, privacy, or user-visible behavior.

## Repo Reconciliation

- `IbudoCommands/Browser/BrowserActionHandlers.swift` currently parses and dispatches only `browser.open_url`; `BuiltInActions` registers that one browser descriptor.
- `ActionContextDeriver` currently has no browser pane context, `KeymapContext` has no `BrowserPane` case, and the shortcut router's pane-context set omits browser panes.
- `IbudoStorage/Configuration/IbudoKeymap.swift` is the default shortcut source. The configuration template renders those bindings rather than maintaining a second default list.
- `ActionRootSearchSource` already filters rows through descriptor context, required payload, and request-aware availability. Payload-free browser-pane actions need no browser-specific Root Search source.
- `AppShellViewMenuDescriptor` and `IbudoAppCommands` already render fixed View-menu sections, use effective shortcut labels, and ask the dispatcher for request-aware availability.
- `BrowserRuntimeHandle` already owns one live WebView, navigation generation, metadata observers, focus, release, and transient `canGoBack`/`canGoForward` context. Extend it; do not create a second WebView registry or history model.
- `BrowserRuntimeComposition.updateContext` already projects WebKit metadata into pane context and the visible surface. It must also invalidate fixed native-menu availability when navigation capability changes.
- `BrowserOpenURLRuntimeActions` already resolves explicit targeted `browser.open_url`, uses `BrowserNavigationInputResolver`, focuses through the pane-focus path, updates the surface, and schedules persistence.
- `BrowserRuntimePaneBridge` currently resolves address input in the view model and calls a direct navigation closure. Browser.03 must replace that entry point with targeted `browser.open_url` dispatch while preserving canonical display and bounded inline failure feedback.
- Browser pane selection already flows through `focusPaneKeyboardOwner`; explicit WebView focus can reuse the installed runtime handle and must still verify AppKit's first responder.
- The address field currently has pane-local focus state but no stable pane-ID registry. Add one narrow weak endpoint owned by browser runtime composition; do not search the global view tree or broadcast notifications.
- `BrowserExternalOpenRequest` currently carries only URL and disposition even though Browser.01 requires the typed external-handoff boundary to carry source identity. Add that source to the request, update every existing request constructor in `BrowserExternalNavigationPolicy` and `BrowserOpenURLRuntimeActions`, add the system-browser disposition required by `browser.open_externally`, and continue using `BrowserExternalURLOpener`.
- Browser action dispatch traces already carry action ID, source, result, workspace-tab ID, pane ID, and pane kind. The external-handoff diagnostic contract additionally requires every accepted or declined attempt to record source, explicit system-browser disposition, scheme, host, and result. Other browser-specific failure traces may add only scheme, host, URL class, and diagnostic code.
- `RuntimeLaunchBootstrapBrowserTests.swift` is already above the SwiftLint warning threshold. Put the cohesive Browser.03 action matrix in an extension file and add only that file to the component-test membership rather than growing the existing file toward an error.
- The known Browser.02 restore-cycle implicit WebView-focus issue remains outside this task. Browser.03 must prove its explicit focus action and avoid regressing restore, but it must not add a separate restore-focus experiment.

## File And Ownership Map

- Modify: `IbudoCore/Keymaps/KeymapContracts.swift`
  Adds the `BrowserPane` keymap context.
- Modify: `IbudoCommands/ActionContextDeriver.swift`
  Derives `BrowserPane` only from the routed browser keyboard owner, including the pane-owned address input.
- Modify: `IbudoCommands/Browser/BrowserActionHandlers.swift`
  Owns validated pane-action payload parsing and the shared command-layer availability/dispatch adapter for all eight browser action IDs.
- Modify: `IbudoCommands/BuiltInActions.swift`
  Registers the seven Browser.03 descriptors with exact contexts, payloads, side effects, titles, and no confirmations.
- Modify: `IbudoStorage/Configuration/IbudoKeymap.swift`
  Adds only `cmd-[`, `cmd-]`, `cmd-r`, and `cmd-l` in `BrowserPane`.
- Modify: `IbudoCommands/ShortcutRouter.swift`
  Treats `BrowserPane` as a pane-owned context while preserving AppKit/WebKit pass-through when a browser action is unavailable.
- Modify: `IbudoCommands/ShortcutResolution.swift`
  Gives `BrowserPane` the effective-shortcut lookup chain `[browserPane, workspaceTab, workspace]`.
- Test: `SwiftPMTests/IbudoCoreSwiftPMTests/KeymapContractSwiftPMTests.swift`
  Proves the new context's stable raw value.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BrowserActionSwiftPMTests.swift`
  Proves descriptors, schemas, parser behavior, dispatch, and side effects.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/BuiltInActionCatalogSwiftPMTests.swift`
  Proves the exact browser action catalog and default binding coverage.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/LocalControlAllowlistSwiftPMTests.swift`
  Proves every browser action remains rejected by local control.
- Test: `SwiftPMTests/IbudoCommandsSwiftPMTests/EffectiveShortcutMapSwiftPMTests.swift`
  Proves BrowserPane lookup inherits workspace-tab and workspace bindings in that order.
- Modify: `IbudoBrowserRuntime/BrowserRuntimeHandle.swift`
  Adds narrow live capability and back/forward/reload operations to the existing WebView protocol, concrete WKWebView adapter, and handle, and supplies its pane identity to WebKit-originated external-handoff policy decisions.
- Create: `SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests/BrowserRuntimeActionSwiftPMTests.swift`
  Proves capability transitions, adapter call-through, reload rules, and no hidden handle creation.
- Create: `Ibudo/Browser/BrowserPaneActionRuntimeActions.swift`
  Preferred shape. Owns fresh target resolution, request-aware availability, app-runtime effects, bounded failures, and surface refresh for pane-scoped browser actions.
- Create: `Ibudo/Browser/BrowserAddressFieldFocusRegistry.swift`
  Owns weak pane-ID keyed address-field endpoints, renderer generation/window validation, full selection after accepted focus, and stale deregistration.
- Modify: `IbudoBrowserRuntime/BrowserExternalNavigationPolicy.swift`
  Adds Browser.01 typed source identity to `BrowserExternalOpenRequest` and typed system-browser disposition without changing popup or external-scheme policy; every policy request constructor supplies its originating browser pane identity.
- Modify: `Ibudo/Browser/BrowserOpenURLRuntimeActions.swift`
  Updates every existing typed external-open request constructor to supply a valid source identity for its originating call path.
- Test: `SwiftPMTests/IbudoBrowserRuntimeSwiftPMTests/BrowserRuntimeStoreSwiftPMTests.swift`
  Proves WebKit-originated typed handoffs preserve the originating browser pane source at the opener boundary.
- Modify: `IbudoBrowserRuntime/BrowserRuntimeDiagnostics.swift`
  Adds only the browser action failure event/code support and accepted/declined external-handoff evidence required for sanitized external-open or focus evidence.
- Modify: `Ibudo/Browser/BrowserExternalURLOpener.swift`
  Continues as the sole `NSWorkspace` adapter for the new system-browser request.
- Modify: `Ibudo/RuntimeComposition/BrowserRuntimeComposition.swift`
  Constructs the address-field registry, records sanitized browser action failures and accepted/declined external handoffs, and refreshes native-menu availability after relevant metadata updates.
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Actions.swift`
  Injects one store-backed browser action handler family for availability and dispatch.
- Modify: `Ibudo/Runtime/BrowserRuntimeCoordinator.swift`
  Passes action dispatch/availability and address-field registration into the renderer without restoring hidden WebViews for action execution.
- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
  Exposes only the narrow browser renderer/action seams needed by runtime composition.
- Modify: `Ibudo/Browser/BrowserPaneViewModel.swift`
  Maps targeted address dispatch outcomes to canonical display and bounded inline feedback; it no longer owns direct WebView navigation.
- Modify: `Ibudo/Browser/BrowserRuntimePaneBridge.swift`
  Emits explicit stable-pane requests, registers the address field, and hosts action-mediated browser chrome.
- Create: `Ibudo/Browser/BrowserPaneChromeControls.swift`
  Preferred cohesive split. Owns Back, Forward, Reload, and the trailing browser action menu without owning effects.
- Modify: `IbudoAppShell/AppChrome/AppShellView.swift`
  Adds one Browser section to the native View-menu descriptor.
- Modify: `Ibudo/IbudoAppCommands.swift`
  Builds browser menu requests from the captured browser keyboard owner, refreshes browser availability, and preserves effective shortcut labels.
- Modify: `IbudoAppShell/Commands/AppShellRouteContextProvider.swift`
  Preserves BrowserPane routing while the browser address input owns AppKit focus.
- Modify: `IbudoTests/BrowserPaneViewModelTests.swift`
  Proves targeted raw-input submission, canonical synchronization, inline failures, address selection, and stale focus-endpoint behavior.
- Create: `IbudoTests/RuntimeLaunchBootstrapBrowserTests+Actions.swift`
  Owns Browser.03 registry-to-runtime, target freshness, capability, effects, focus, diagnostics, and surface-refresh coverage.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+KeyboardDispatch.swift`
  Proves default browser shortcuts, address-input `cmd-l`, and unavailable shortcut pass-through.
- Modify: `IbudoTests/CommandRoutingLaunchBootstrapTests+ViewMenu.swift`
  Proves Browser section order, captured target payloads, effective labels, and request-aware disabled state.
- Modify: `SwiftPMTests/IbudoCommandsSwiftPMTests/ActionRootSearchSourceSwiftPMTests.swift`
  Proves browser rows appear only in fresh browser context and disappear when unavailable.
- Modify: `project.yml`
  Excludes the new Browser.03 action-test extension from wildcard `IbudoUnitTests` membership and explicitly includes it in `IbudoComponentTests`; no broader target membership change.
- Generated: `Ibudo.xcodeproj/project.pbxproj`
  Changes only as produced by `just generate` for the new source/test files.
- Create after all evidence and user signoff: `docs/specs/2026-07-20-ibudo-browser-03-completion.md`
  Records acceptance evidence and held boundaries.
- Modify after all evidence and user signoff: `docs/specs/2026-06-02-ibudo-task-completion.md`
  Marks only `browser.03` complete and links its completion record.

## Explicit Non-Goals

- Do not add `browser.stop`, `browser.open_devtools`, hard reload, cache controls, swipe navigation, find-in-page, zoom, history UI, bookmarks, downloads, permissions UI, popups, profiles, or private browsing.
- Do not add DOM automation, JavaScript evaluation, screenshots, click/type/fill/wait actions, cookies, storage, browser scripting, or native page bridges.
- Do not add port-to-browser, GitHub PR, terminal-link, remote-loopback, tunnel, proxy, or remote-capability workflows.
- Do not persist WebKit history or add browser session fields, migrations, restoration machinery, or a parallel navigation model.
- Do not expose any browser action to local control.
- Do not add a notification bus, generic action-feedback framework, global address-field lookup, or process-wide focus notification.
- Do not independently solve the Browser.02 restore-cycle implicit WebView-focus follow-up.
- Do not change search providers, configuration, URL normalization, external-scheme popup policy, or browser profile data stores.

## Contractual Invariants And Failure Safety

- The registered set is exactly `browser.open_url`, `browser.back`, `browser.forward`, `browser.reload`, `browser.copy_url`, `browser.focus_webview`, `browser.focus_address_bar`, and `browser.open_externally`.
- `browser.open_url` retains its existing optional `url`, `profile_id`, `workspace_tab_id`, and `pane_id` payload. Every pane-scoped action accepts only optional `workspace_tab_id` and `pane_id` strings.
- Explicit chrome/address requests always include both stable IDs. Payload-free palette and shortcut requests use the captured browser keyboard owner and captured workspace tab.
- Availability and dispatch independently re-resolve the target. A closed, moved, wrong-kind, tab-mismatched, missing-runtime, or capability-stale target cannot retarget another pane.
- Back and Forward require the live handle plus the matching current capability. Reload requires a live handle with a current embedded page. None may create or restore a handle merely to execute.
- Each accepted Back, Forward, or Reload advances the handle's navigation generation before calling WebKit so metadata from the previous navigation cannot overwrite the new result.
- Copy URL requires a freshly resolved current URL. It intentionally replaces the general pasteboard by clearing it and writing one exact string; a failed write reports `browser_pasteboard_write_failed` and leaves browser/session state unchanged, although the system pasteboard may already be cleared as required by the operation order.
- Open Externally accepts only the current `http` or `https` URL and sends it through the typed opener with system-browser disposition. A decline creates bounded visible pane feedback and sanitized diagnostics, reports `browser_external_open_failed`, and otherwise leaves page, focus target, persistence, and external state unchanged.
- Focus WebView first claims the exact browser pane through the existing focus coordinator, then succeeds only if the installed handle reports the intended WebView as first responder in the intended window.
- Focus Address Bar first claims the exact browser pane, then uses the current pane-ID endpoint. It succeeds only after the intended window accepts the installed field as first responder and the field selects its full contents.
- A renderer replacement or detach invalidates its address endpoint. A stale endpoint cannot focus another pane or window.
- Repeating `cmd-l` while the address field is first responder selects the complete canonical address again.
- Address submission dispatches targeted `browser.open_url` with raw text. Success adopts canonical pane context; failure keeps the page unchanged and shows only bounded inline feedback.
- Disabled fixed controls/menu items remain visible; normal Root Search hides unavailable rows. Unavailable browser shortcuts pass through to AppKit/WebKit.
- Back/forward metadata transitions refresh the visible chrome and native-menu availability without polling or a second cache.
- Action traces retain the existing action/source/result/target fields. Every accepted or declined `browser.open_externally` attempt records source, explicit `systemBrowser` disposition, scheme, host, and result. Other browser diagnostics may record classification and code, but no diagnostic may record full URLs, queries, fragments, address input, clipboard values, page/DOM content, or screenshots.
- Use these bounded codes consistently: `invalid_browser_pane_action_payload`, `browser_target_missing`, `browser_target_not_browser`, `browser_target_tab_mismatch`, `missing_browser_runtime`, `browser_back_unavailable`, `browser_forward_unavailable`, `browser_reload_unavailable`, `browser_current_url_missing`, `browser_current_url_unsupported`, `browser_pasteboard_write_failed`, `browser_external_open_failed`, `browser_webview_focus_rejected`, `browser_address_focus_missing`, `browser_address_focus_stale`, and `browser_address_focus_rejected`. Target/freshness/capability failures return `ActionUnavailable`; system-effect refusals after a valid target return browser-domain failures.

## Task Order

```text
Task 1 command contracts and BrowserPane routing
  -> Task 2 live navigation operations and fresh target resolution
  -> Task 3 copy, external handoff, and explicit focus effects
  -> Task 4 action-mediated chrome and shared command surfaces
  -> Task 5 full verification, user acceptance, and closeout
```

Each task must compile and leave its implemented surface coherent. Do not expose a default shortcut or visible control until its registry descriptor, request-aware availability, and runtime handler are working.

### Task 1: Define Browser Action And Keymap Contracts

**Goal:** Commands and configuration can represent the exact Browser.03 action family and a browser-pane routing context without exposing any new runtime behavior prematurely.

**Files / Ownership:**

- Modify the Core, Commands, `IbudoCommands/ShortcutResolution.swift`, and focused SwiftPM test files listed for action descriptors and keymap contracts; defer Storage default bindings to Task 4.
- Discovery: re-check existing default-keymap collision tests and effective shortcut-map overlap rules before adding BrowserPane defaults in Task 4.

**Contract Delta:**

- Add `KeymapContext.browserPane` with raw value `BrowserPane`.
- Derive it only when `ActionContextSnapshot.keyboardOwnerPane.kind == .browser`; a merely selected browser pane is insufficient.
- Add the effective-shortcut lookup chain `[browserPane, workspaceTab, workspace]` so browser panes retain workspace-tab and workspace shortcut inheritance.
- Generalize `BrowserActionHandlers` so `browser.open_url` retains its request type while the seven pane actions share validated stable-target payload parsing and injected availability/dispatch.
- Register exact titles, browser category, browser-pane context, optional stable-ID schema, side effects, and no confirmations:
  - Back, Forward, Reload: session-mutating.
  - Copy URL and Open Externally: external-state mutating.
  - Focus WebView and Focus Address Bar: no durable or external-state side effect.
- Keep every browser descriptor outside the local-control allowlist.

**Required Evidence:**

1. Update focused tests first and confirm they fail because the context/descriptors do not exist or only `browser.open_url` is registered.
2. Run:

```sh
swift test --filter KeymapContractSwiftPMTests
swift test --filter BrowserActionSwiftPMTests
swift test --filter BuiltInActionCatalogSwiftPMTests
swift test --filter LocalControlAllowlistSwiftPMTests
swift test --filter EffectiveShortcutMapSwiftPMTests
```

3. Implement the smallest command contracts and rerun the same commands to green.

**Implementation Guidance:**

- Keep payload parsing in `IbudoCommands`; keep workspace lookup, WebKit, AppKit, pasteboard, and external opening in app/runtime modules.
- Prefer one generic pane-action availability and dispatch closure keyed by the validated action ID over seven duplicate command adapters.
- Leave new runtime closures unavailable by default so the pure built-in registry remains safe.

**Allowed Freedom:**

- Split browser payload types into a second Commands file if `BrowserActionHandlers.swift` would otherwise cross the file-length error threshold.

**Do Not Change:**

- Do not change `browser.open_url` behavior, add shortcuts yet, add controls, or add runtime side effects.
- Do not change how non-browser pane contexts are derived.

**Replan If:**

- Adding BrowserPane creates an unresolved shortcut-context overlap with Workspace, WorkspaceTab, or native editing ownership that cannot be handled through the existing context graph.

### Task 2: Add Live Navigation Operations And Fresh Target Resolution

**Goal:** Back, Forward, and Reload dispatch through the registry to the exact live browser runtime and track WebKit capability changes across chrome and native-menu availability.

**Files / Ownership:**

- Modify `IbudoBrowserRuntime/BrowserRuntimeHandle.swift` and browser runtime tests.
- Create the app-runtime browser action owner and the cohesive component-test extension.
- Modify browser/runtime command composition, menu-availability invalidation, `project.yml`, and generated project membership as listed above. Exclude `RuntimeLaunchBootstrapBrowserTests+Actions.swift` from wildcard `IbudoUnitTests` membership and explicitly include it in `IbudoComponentTests`.

**Contract Delta:**

- Extend `BrowserWebView` and the WKWebView adapter with narrow back, forward, and reload operations plus the minimum live capability snapshot needed for availability.
- The handle validates capability immediately before call-through. Back/forward unavailable transitions do not call WebKit; reload requires a current embedded page.
- Add one resolver that returns the owning workspace/tab/pane and live handle from either explicit identity or captured browser keyboard ownership.
- Validate explicit/captured tab identity, current pane kind, pane existence, and action-specific live capability at both availability and dispatch.
- Never call `prepareHandle` from a pane action. A missing handle is `missing_browser_runtime`.
- Refresh request-aware View-menu availability when WebKit metadata changes `canGoBack`, `canGoForward`, current URL, or loading state.

**Required Evidence:**

1. Add failing SwiftPM tests for handle call-through/capability refusal and failing component tests for explicit/captured resolution, no selected-pane fallback, stale/closed/moved/wrong-kind/tab-mismatched targets, missing handle, and changing Back/Forward availability.
2. Run:

```sh
swift test --filter BrowserRuntimeActionSwiftPMTests
swift test --filter BrowserActionSwiftPMTests
just generate
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
```

3. Implement and rerun to green. Inspect `git diff -- Ibudo.xcodeproj/project.pbxproj project.yml` to confirm the new action-test extension is absent from `IbudoUnitTests`, present in `IbudoComponentTests`, and no other target membership changed.

**Implementation Guidance:**

- Use `WorkspaceStore.workspace(containingPaneContentID:)` and the owning tab store for explicit IDs; do not start from the selected tab store.
- For payload-free actions, require both the captured browser keyboard owner and its captured workspace tab, then re-resolve both against the current store.
- Reuse the current WebKit metadata observer/generation path as the capability source; do not poll WebKit or persist a second capability cache.

**Allowed Freedom:**

- The live capability snapshot may be exposed by `BrowserRuntimeHandle` or its WebView adapter, provided it remains transient, main-actor owned, and tested at dispatch time.

**Do Not Change:**

- Do not implement copy, external open, focus endpoints, chrome, shortcuts, or menu rows in this task.
- Do not reconstruct history or create a runtime for hidden/restored panes.

**Replan If:**

- The existing metadata-generation contract cannot establish dispatch-time capability without a second history owner.
- Stable pane identity is not unique across the live workspace store.

### Task 3: Add Copy, External Handoff, And Explicit Focus Effects

**Goal:** The remaining pane actions perform their exact AppKit/system effects through typed, testable adapters and produce bounded, privacy-safe failures.

**Files / Ownership:**

- Create the address-field focus registry.
- Modify the app-runtime action owner, browser runtime composition, typed external request/disposition, diagnostics, renderer registration, and focused tests listed above.

**Contract Delta:**

- Copy the exact `currentURL.absoluteString` after fresh target resolution by clearing and writing one general-pasteboard string.
- Add Browser.01 source identity to `BrowserExternalOpenRequest` and `.systemBrowser` to `BrowserExternalNavigationDisposition`; update the existing policy and open-URL request constructors so no typed handoff omits its authoritative source.
- `browser.open_externally` accepts only current `http`/`https` URLs and passes `.browserPane(freshlyResolvedPaneID)` with `.systemBrowser` through the sole typed opener boundary.
- On external-open decline, set the existing bounded browser error on the exact pane, update its visible surface, and return `browser_external_open_failed`.
- For every accepted or declined external-open attempt, record privacy-safe diagnostic evidence containing source, explicit `systemBrowser` disposition, scheme, host, and result.
- Focus WebView claims the exact pane through the existing focus coordinator and succeeds only after the installed WebView confirms first-responder ownership in the intended window.
- Register a weak address-field endpoint by pane ID and renderer generation. Focus Address Bar claims the pane, validates endpoint/window freshness, focuses the exact field, and selects all only after accepted AppKit focus.
- Produce distinct bounded codes for missing/stale target, wrong kind/tab mismatch, runtime/capability absence, unsupported URL, pasteboard failure, external decline, WebView focus rejection, and missing/stale/rejected address focus.

**Required Evidence:**

1. Add failing tests for exact URL copy, pasteboard refusal, the typed opener request preserving URL plus `.browserPane(freshlyResolvedPaneID)` and `.systemBrowser`, existing policy/open-URL request constructors preserving their typed source, non-http(s) refusal, decline feedback, accepted and declined external-handoff diagnostics preserving source/disposition/result plus scheme and host without sensitive URL components, WebView first-responder confirmation, address-field first-responder confirmation/full selection, stale renderer rejection, and wrong-window rejection.
2. Run:

```sh
swift test --filter BrowserRuntimeActionSwiftPMTests
swift test --filter BrowserRuntimeDiagnosticsSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/BrowserPaneViewModelTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
```

3. Implement and rerun to green.

**Implementation Guidance:**

- Inject the existing `RuntimeLaunchInputs.Presentation.pasteboardCopyResult` closure and the current typed external opener into the runtime action owner; do not create another pasteboard adapter or import AppKit into Commands or Core.
- Reuse `focusPaneKeyboardOwner` for pane ownership, but treat its success as only the prerequisite. The action result depends on the final intended first responder.
- Register/unregister the address endpoint from the representable lifecycle and keep only weak view references.
- Use the existing browser pane error field and surface update path. Do not add a generic toast or notification subsystem.

**Allowed Freedom:**

- The focus endpoint may expose a small result enum or return `ActionUnavailable`/failure data directly, as long as missing, stale, wrong-window, and rejected focus remain distinguishable.

**Do Not Change:**

- Do not schedule a session write for successful copy, focus, or external open.
- Do not inspect DOM focus, search global view hierarchies, or alter popup/external-scheme behavior.

**Replan If:**

- The existing route context cannot identify the intended native window without adding a process-global focus heuristic.
- `NSPasteboard` behavior cannot be deterministically isolated behind the narrow adapter in component tests.

### Task 4: Route Browser Chrome And Shared Command Surfaces

**Goal:** Browser chrome, address submission, Root Search, View menu, and default shortcuts expose the same request-aware action behavior without direct runtime calls.

**Files / Ownership:**

- Modify the browser view model, bridge, renderer/coordinator injection, keymap defaults/router, route context, native View menu, app command dispatch, Root Search tests, and keyboard/menu tests listed above.
- Create the cohesive browser chrome-controls file if needed to keep `BrowserRuntimePaneBridge.swift` below the file-length error threshold.

**Contract Delta:**

- Add compact Back, Forward, and Reload controls beside the address field.
- Add Copy URL, Focus Address Bar, Focus WebView, and Open Externally to one compact trailing menu.
- Keep the existing New Browser Pane native-menu action. Add one Browser section to View with the seven pane-scoped actions and effective shortcut labels.
- Every control and address submission sends `workspace_tab_id` and `pane_id` captured from its render request.
- Address submission sends raw text through targeted `browser.open_url`. It preserves search, URL normalization, validation, canonical display, and no-duplicate-pane behavior.
- Add BrowserPane defaults only for `cmd-[`, `cmd-]`, `cmd-r`, and `cmd-l`. Copy URL must not claim `cmd-c`; the other actions remain configurable without defaults.
- Root Search shows available payload-free browser actions only while a fresh browser keyboard owner exists.
- Fixed chrome/menu actions remain visible and ask the same evaluator for disabled state.
- Browser shortcuts that are unavailable, or active while another native/panel/composer/modal owner has focus, pass through to AppKit/WebKit. Repeated `cmd-l` from the address field still dispatches and selects the full address.

**Required Evidence:**

1. Add failing tests for exact default bindings, BrowserPane context from WebView/address focus, Root Search visibility, fixed disabled states, stable chrome/menu payloads, effective shortcut labels, raw address dispatch, canonical update, inline failure, multiple-pane targeting, native-input `cmd-l`, and unavailable pass-through.
2. Run:

```sh
swift test --filter IbudoKeymapLoaderSwiftPMTests
swift test --filter BuiltInActionCatalogSwiftPMTests
swift test --filter ActionRootSearchSourceSwiftPMTests
swift test --filter ShortcutRouterSwiftPMTests
just focused-test IbudoComponentTests IbudoComponentTests/BrowserPaneViewModelTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests
```

3. Implement and rerun to green.

**Implementation Guidance:**

- Give the renderer a narrow `dispatch(ActionRequest)` and `canDispatch(ActionRequest)` seam. Use the existing traced user-action dispatch and post-dispatch observation path so source/result traces and menu/persistence observers remain consistent.
- Build stable payloads at the control/address/menu boundary; runtime resolution remains authoritative.
- Let Root Search use its current generic action source. Add browser-specific production code only if tests prove the generic context/availability path is insufficient.
- Preserve native text editing ownership except for resolved BrowserPane shortcuts. Do not broadly intercept `cmd-c` or plain navigation/editing keys.

**Allowed Freedom:**

- Use existing `IconActionButton` or an equivalent compact existing control pattern.
- The trailing menu's icon and control grouping may follow current pane chrome conventions as long as the specified actions, labels, availability, and targeting remain intact.

**Do Not Change:**

- Do not add stop behavior while loading, extra shortcuts, a second URL resolver, a browser-specific palette implementation, or direct WebKit/AppKit system effects in views.

**Replan If:**

- Address submission cannot receive the canonical accepted pane context through the existing surface projection without reintroducing direct navigation.
- Native menu or shortcut routing cannot preserve unavailable pass-through through request-aware dispatch.

### Task 5: Verify Real Behavior And Close Out Browser.03

**Goal:** Establish automated, build, privacy, regression, and user-owned interaction evidence before marking Browser.03 complete.

**Files / Ownership:**

- Verify every production/test/config file changed by Tasks 1-4.
- Create the completion document and update the tracker only after all automated checks pass and the user provides interactive acceptance.

**Required Evidence:**

1. Run the focused SwiftPM matrix:

```sh
swift test --filter KeymapContractSwiftPMTests
swift test --filter BrowserActionSwiftPMTests
swift test --filter BuiltInActionCatalogSwiftPMTests
swift test --filter LocalControlAllowlistSwiftPMTests
swift test --filter EffectiveShortcutMapSwiftPMTests
swift test --filter ActionRootSearchSourceSwiftPMTests
swift test --filter ShortcutRouterSwiftPMTests
swift test --filter BrowserRuntimeActionSwiftPMTests
swift test --filter BrowserRuntimeStoreSwiftPMTests
swift test --filter BrowserRuntimeDiagnosticsSwiftPMTests
```

2. Build once for testing, then run the focused Xcode suites through repository recipes with coverage disabled and serial workers:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/BrowserPaneViewModelTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
just focused-test IbudoComponentTests IbudoComponentTests/CommandRoutingLaunchBootstrapTests
just focused-test IbudoIntegrationTests IbudoIntegrationTests/CommandRoutingLaunchBootstrapTests
```

3. Run browser-adjacent regression suites that protect close/release, restore, search, terminal context, focus, command palette, and native menu behavior:

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapSessionRestoreTests
just focused-test IbudoUnitTests IbudoUnitTests/FocusTransitionCoordinatorTests
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapTests
just build-debug-app
```

4. Run repository policy and scope checks:

```sh
swiftlint lint --no-cache --only-rule file_length
git diff --check
git status --short
git diff --stat
```

   For each new file, run `git diff --no-index --check /dev/null <file>` and accept exit 1 only when it prints no whitespace diagnostics. Inspect the generated project diff and the full source/test diff for intended scope.

5. Run scoped exclusion/privacy scans over production, tests, and configuration paths. Expected result: no Browser.03 additions for automation/local-control exposure and no forbidden sensitive trace values:

```sh
rg -n "evaluateJavaScript|takeSnapshot|browser\.(stop|open_devtools|navigate)|local-control.*browser|browser.*local-control" Ibudo IbudoCore IbudoCommands IbudoAppShell IbudoBrowserRuntime IbudoStorage SwiftPMTests IbudoTests project.yml
rg -n "query|fragment|clipboard|addressText|page content|DOM|screenshot" Ibudo/Browser IbudoBrowserRuntime/BrowserRuntimeDiagnostics.swift Ibudo/ActionRuntimeTracing.swift
```

   Inspect every hit; expected existing symbols or tests are not failures, but no new diagnostic value may serialize a full URL, query, fragment, address input, clipboard value, or page content. Confirm accepted and declined `browser.open_externally` evidence records source, explicit `systemBrowser` disposition, scheme, host, and result.

6. Build and hand the user the exact debug app plus this interactive acceptance checklist:
   - Back, Forward, and Reload enable and behave correctly across real navigation.
   - Browser chrome, View menu, Root Search, and `cmd-[`, `cmd-]`, `cmd-r`, `cmd-l` affect only the focused browser pane with multiple browser and terminal panes open.
   - Browser actions are hidden or disabled while terminal, panel, composer, modal, or unrelated native input owns focus.
   - Copy URL copies the displayed canonical URL.
   - Open Externally opens the current page in the default system browser; a controlled declined-handoff test shows bounded failure.
   - Focus WebView moves typing/navigation into page content without changing the last terminal-like target.
   - `cmd-l` focuses the correct address field, selects all, and repeats correctly while the address field is already focused.
   - Address submission still supports configured search, URL normalization, validation feedback, canonical display, and no duplicate pane.

7. Stop and wait for explicit user acceptance. Do not create completion evidence or change the tracker while any interactive item is rejected or unverified.
8. After acceptance, create `docs/specs/2026-07-20-ibudo-browser-03-completion.md`, link the automated and user-owned evidence, update only the `browser.03` tracker row to `Complete`, then rerun:

```sh
git diff --check
git diff --no-index --check /dev/null docs/specs/2026-07-20-ibudo-browser-03-completion.md
git status --short
```

**Implementation Guidance:**

- Treat a user-reported focus, targeting, disabled-state, or interaction failure as unresolved even if automated tests pass.
- Record supplemental automated UI or trace evidence separately from user acceptance.
- Keep the completion document factual: commands, results, runtime evidence, user signoff, held boundaries, and remaining out-of-scope Browser.02 restore-focus follow-up.

**Allowed Freedom:**

- Add a deterministic local static page fixture for navigation-state acceptance if network timing makes repeatable evidence unreliable; keep it test-only and do not add browser automation APIs.

**Do Not Change:**

- Do not mark `browser.04`, `git-changes.09`, Browser.02 restore focus, or any unrelated task complete.
- Do not commit, publish, or merge without an explicit request.

**Replan If:**

- Any action can affect a pane other than the explicit/captured target.
- AppKit cannot confirm the intended WebView/address field as first responder.
- Browser actions appear in local control or excluded automation surface scans.
- Native menu availability lags live WebKit capability after the existing projection refresh path is used.
- User-owned UI acceptance finds unresolved focus, targeting, canonical-address, pass-through, or disabled-state behavior.

## Final Verification Matrix

Completion requires all of the following in one verified implementation state:

- Exact eight-action registration, schemas, contexts, side effects, and no confirmations.
- BrowserPane context/default shortcuts and unavailable AppKit/WebKit pass-through.
- Explicit/captured stable target re-resolution with no selected-pane fallback.
- Live Back/Forward/Reload capability checks and WebKit call-through without hidden runtime creation.
- Exact URL copy plus browser-domain pasteboard failure.
- Typed system-browser opening, decline feedback, and privacy-safe accepted/declined diagnostics containing source, explicit system-browser disposition, scheme, host, and result.
- WebView/address focus success only after intended-window first-responder confirmation.
- Action-mediated chrome/address/menu/palette/shortcut routing with fresh availability.
- No local-control exposure, browser automation, new persistence field, history reconstruction, or out-of-scope workflow.
- Passing focused SwiftPM/Xcode regressions, debug build, repository-wide file-length lint, whitespace checks, generated-project inspection, and scope/privacy scans.
- Explicit user acceptance of the interactive checklist.
- Completion document and only the `browser.03` tracker row updated after that acceptance.
