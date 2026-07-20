# Browser Search Engine Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Let browser address input and `browser.open_url` search with DuckDuckGo by default, with Google available through startup TOML configuration.

**Architecture:** Add one pure resolver in `IbudoCore` above `BrowserURLPolicy`. Pass the startup-selected engine through the existing runtime composition into both browser entry points. Keep URL safety classification, browser profiles, and command payloads unchanged.

**Tech Stack:** Swift, SwiftPM, XCTest, AppKit/WKWebView runtime composition, TOML configuration.

**Source Spec:** `docs/specs/2026-07-20-ibudo-browser-02-search-engine-followup-design.md`

---

## Task 1: Define and test shared search resolution

**Goal:** Resolve ordinary text into a provider search URL while preserving every existing explicit URL, unsafe-scheme, malformed URL, and local-path decision.

**Files:**

- Add: `IbudoCore/Browser/BrowserNavigationInputResolver.swift`
- Modify: `IbudoCore/Browser/BrowserURLPolicy.swift`
- Add: `SwiftPMTests/IbudoCoreSwiftPMTests/BrowserNavigationInputResolverSwiftPMTests.swift`

**Contract delta:** Add `BrowserSearchEngine` with only `duckduckgo` and `google`, defaulting to DuckDuckGo. Add resolver-owned denials for an overlong generated URL and an unavailable provider URL. The maximum generated URL length is 2,048 characters.

**Required evidence:**

1. Add failing tests for DuckDuckGo default output, Google output, percent encoding, 2,048-character enforcement, explicit malformed input, unsafe schemes, and local paths.
2. Run `swift test --filter BrowserNavigationInputResolverSwiftPMTests` and confirm the expected compile/test failure.
3. Implement the smallest resolver and rerun the same command to green.

**Guidance:** Use `URLComponents` and `URLQueryItem`. Delegate non-search classifications to `BrowserURLPolicy`; only reinterpret its `.searchTerm` result and whitespace-only malformed input that has no explicit scheme or local-path intent.

**Do not change:** Existing URL normalization, external handoff, unsafe-scheme policy, command payload name, browser profiles, or history/restoration data.

**Replan if:** Supporting ordinary text requires weakening an explicit malformed, unsafe, or local-path denial.

## Task 2: Load the startup search engine configuration

**Goal:** Parse `[browser] default_search_engine` with DuckDuckGo as the default and Google as the only alternative.

**Files:**

- Modify: `IbudoStorage/Configuration/IbudoConfig.swift`
- Modify: `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- Modify: `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
- Modify: `SwiftPMTests/IbudoConfigurationSwiftPMTests/IbudoConfigLoaderSwiftPMTests.swift`
- Modify: `SwiftPMTests/IbudoConfigurationSwiftPMTests/ConfigurationTemplateWriterSwiftPMTests.swift`

**Contract delta:** Add `IbudoConfig.browser.defaultSearchEngine`. Unknown values follow the loader's existing enum-validation behavior. Configuration remains startup-only.

**Required evidence:**

1. Add failing tests for the default, `google`, invalid engine rejection, and generated template.
2. Run `swift test --filter IbudoConfigurationSwiftPMTests` and confirm the expected failure.
3. Implement parsing/template output and rerun the same command to green.

**Guidance:** Reuse the loader's existing enum helper and template conventions.

**Do not change:** Configuration precedence, reload behavior, UserDefaults, or unrelated template sections.

**Replan if:** The existing enum parser cannot report the invalid value through the established configuration diagnostic path.

## Task 3: Route both browser entry points through the resolver

**Goal:** Apply identical search behavior to the in-pane address field and `browser.open_url`.

**Files:**

- Modify: `Ibudo/Browser/BrowserPaneViewModel.swift`
- Modify: `Ibudo/Browser/BrowserRuntimePaneBridge.swift`
- Modify: `Ibudo/Browser/BrowserOpenURLRuntimeActions.swift`
- Modify: `Ibudo/Runtime/BrowserRuntimeCoordinator.swift`
- Modify: `Ibudo/Runtime/IbudoRuntime.swift`
- Modify: `Ibudo/RuntimeComposition/BrowserRuntimeComposition.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchInputs.swift`
- Modify: `Ibudo/RuntimeComposition/RuntimeLaunchComposition.swift`
- Modify: `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Actions.swift`
- Modify: `Ibudo/RuntimeLaunchBootstrap.swift`
- Modify: `IbudoTests/BrowserPaneViewModelTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapBrowserTests.swift`

**Contract delta:** Startup composition passes the selected engine into both entry points. The address placeholder becomes `Search or enter URL`. Overlong searches show `Search query is too long.` Provider construction failure shows `Search is unavailable.`

**Required evidence:**

1. Change/add focused tests so search input must load the correct provider URL from both entry points; confirm the existing rejection behavior fails first.
2. Run `just focused-test IbudoComponentTests IbudoComponentTests/BrowserPaneViewModelTests` and `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapBrowserTests`.
3. Implement composition and UI changes, regenerate the project because a production source file was added, then rerun both focused suites to green.

**Guidance:** Keep the selected engine immutable for the runtime lifetime. Pass it through existing composition structs rather than introducing a service or notification mechanism.

**Do not change:** Pane creation, web-view profiles/data stores, focus behavior, external browser handoff, command registration, or browser restoration.

**Replan if:** The engine cannot reach both consumers through existing startup composition without adding mutable global state.

## Task 4: Verify the complete change

**Goal:** Establish that the implementation matches the spec without broadening scope.

**Files:** All files changed by Tasks 1-3 plus the design and plan documents.

**Required evidence:**

1. Run the affected SwiftPM test targets.
2. Run the two focused Xcode browser test suites with coverage disabled through `just focused-test`.
3. Run `swiftlint lint --no-cache --only-rule file_length` across the repository and require exit status 0.
4. Run `git diff --check` and the new-file no-index whitespace checks.
5. Inspect `git diff --stat`, `git status --short`, and the final diff for scope.

**Do not change:** Unrelated source or tests. Do not commit.

**Replan if:** Any focused regression indicates the shared resolver changed an existing URL safety or navigation contract.
