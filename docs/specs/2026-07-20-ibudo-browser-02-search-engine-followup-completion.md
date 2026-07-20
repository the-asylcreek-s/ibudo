# Ibudo Browser Search Engine Follow-up Completion

Date: 2026-07-20

Follow-up to: `browser.02` Basic Browser Pane

Status: **Complete**

## Scope Completed

- Added one shared browser navigation input resolver above the existing
  `BrowserURLPolicy` safety boundary.
- Made ordinary single-word and multiword input search with DuckDuckGo by
  default.
- Added Google as the only alternative through startup TOML configuration:

  ```toml
  [browser]
  default_search_engine = "google"
  ```

- Routed both the in-pane address field and `browser.open_url` through the same
  resolver.
- Constructed fixed HTTPS provider URLs with `URLComponents` and `URLQueryItem`.
- Preserved existing URL normalization, empty-pane handling, external handoff,
  and explicit unsafe, internal, malformed, file, and local-path denials.
- Enforced the 2,048-character generated URL limit with the visible
  `Search query is too long.` validation.
- Changed the address-field placeholder to `Search or enter URL`.
- Kept the selected engine immutable for the runtime lifetime and passed it
  through the existing startup composition.

## Boundary Held

- No browser profile, WebKit data-store, pane-context, or session schema change.
- No search engines beyond DuckDuckGo and Google.
- No provider registry, custom URL template, or provider validation UI.
- No Safari or default-browser search preference import.
- No search suggestions, autocomplete popup, ranking, or search-history store.
- No per-profile, per-pane, or per-workspace search-engine selection.
- No Settings UI or live configuration reload.
- No new browser action, shortcut, local-control exposure, or automation surface.
- No changes to browser back, forward, reload, stop, external opening, focus,
  DevTools, downloads, or port workflows.
- Search submissions continue through the existing resolved-URL navigation,
  persistence, restore, and WebKit failure paths.

## Accepted Follow-up Fix

Computer Use verification found that a successful search navigated correctly
but left the raw query visible while the native address field remained focused.
The address-field submit coordinator now synchronizes the accepted canonical URL
back into the native field immediately after submission. A focused component
regression test covers this interaction.

## Evidence Map

- Design:
  `docs/specs/2026-07-20-ibudo-browser-02-search-engine-followup-design.md`.
- Plan: `docs/plans/2026-07-20-ibudo-browser-search-engine.md`.
- Shared resolver and engine contract:
  `IbudoCore/Browser/BrowserNavigationInputResolver.swift`.
- Preserved URL safety boundary: `IbudoCore/Browser/BrowserURLPolicy.swift`.
- Configuration model, parsing, and starter template:
  `IbudoStorage/Configuration/IbudoConfig.swift`,
  `IbudoStorage/Configuration/IbudoConfigLoader.swift`, and
  `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`.
- Pane entry point: `Ibudo/Browser/BrowserPaneViewModel.swift` and
  `Ibudo/Browser/BrowserRuntimePaneBridge.swift`.
- Action entry point: `Ibudo/Browser/BrowserOpenURLRuntimeActions.swift`.
- Startup injection: `Ibudo/RuntimeLaunchBootstrap.swift`,
  `Ibudo/RuntimeComposition/`, and `Ibudo/Runtime/BrowserRuntimeCoordinator.swift`.
- Pure resolver coverage:
  `SwiftPMTests/IbudoCoreSwiftPMTests/BrowserNavigationInputResolverSwiftPMTests.swift`.
- Configuration coverage:
  `SwiftPMTests/IbudoConfigurationSwiftPMTests/`.
- Pane and runtime coverage: `IbudoTests/BrowserPaneViewModelTests.swift` and
  `IbudoTests/RuntimeLaunchBootstrapBrowserTests.swift`.

## Recorded Verification

### Test-first evidence

- Resolver coverage failed to compile before the engine and resolver contracts
  existed, then passed after the minimal implementation.
- Configuration coverage failed before `IbudoConfig.browser` and the TOML key
  existed, then passed after parsing and template output were added.
- Browser component coverage failed before both entry points accepted searches,
  then passed after shared resolver injection.
- The canonical address-field regression failed with the raw query still visible,
  then passed after native-field synchronization was added.

### Automated evidence

```sh
swift test --filter BrowserNavigationInputResolverSwiftPMTests
```

Result: 11 tests passed. Coverage includes both providers, the DuckDuckGo
default, encoding as one query item, the exact generated URL limit, and
preservation of existing URL-policy results.

```sh
swift test --filter IbudoConfigurationSwiftPMTests
```

Result: 48 tests passed across 8 suites. Coverage includes the DuckDuckGo
default, Google parsing, invalid engine rejection, and configuration-template
output.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/BrowserPaneViewModelTests
```

Result: 10 tests passed. Coverage includes DuckDuckGo and Google navigation,
overlong-query feedback, existing browser-pane behavior, and immediate canonical
address display.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests
```

Result: 13 tests passed. Coverage includes default DuckDuckGo behavior,
configured Google behavior, `browser.open_url`, pane targeting, focus, runtime
release, and restored browser preparation.

```sh
swiftlint lint --no-cache --only-rule file_length
```

Result: exited successfully after checking 845 Swift files, with 24
warning-level findings and 0 serious findings.

```sh
git diff --check
```

Result: clean. The implementation's new-file no-index checks also produced no
whitespace diagnostics, and Xcode project generation left
`Ibudo.xcodeproj/project.pbxproj` unchanged.

### Runtime UI evidence

The current debug build was exercised through Computer Use against the exact
DerivedData application bundle. With default configuration:

- the browser address field displayed `Search or enter URL`;
- submitting `ibudo canonical url smoke test` immediately displayed
  `https://duckduckgo.com/?q=ibudo%20canonical%20url%20smoke%20test`; and
- the pane loaded the corresponding DuckDuckGo results page.

Google provider selection is covered by configuration, resolver, pane, and
runtime tests.

### User-owned UI acceptance

On 2026-07-20, the user signed off the browser search UI and interaction. This
accepts the address-field presentation, query submission, canonical URL display,
and resulting browser navigation. Google configuration remains supported by the
recorded automated evidence.

## Publication State

The implementation, design, plan, tests, and this completion document are
published together on `main`. The commit containing this document is the shipped
record for the follow-up.

## Tracker Scope

The canonical tracker already marks `browser.02` complete. This work is a narrow
follow-up to that completed task rather than a new catalog task. The user asked
for the completion document only, so the tracker was not changed.

## Current Assessment

**COMPLETE.** Browser address input and `browser.open_url` now search
with DuckDuckGo by default, support Google through the startup configuration,
preserve the existing browser safety boundary, and have passing pure,
configuration, component, runtime, lint, diff, live debug-app, and user-owned UI
acceptance evidence.
