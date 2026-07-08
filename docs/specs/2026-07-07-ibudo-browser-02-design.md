# Ibudo Browser 02 Design

Date: 2026-07-07
Task: `browser.02: Basic Browser Pane`

## Brainstorm Result

No user-facing clarification is needed before writing this spec.

The catalog, completion tracker, accepted `browser.01` policy, pane/context
contracts, completed pane operations, completed restore path, current code seams,
and local reference scan answer the remaining product questions. `browser.02`
should add the first real WKWebView-backed browser pane. It should not add the
full browser action family, port-to-browser workflow, PR browser workflow,
browser automation, remote browser proxying, downloads UI, history/bookmarks, or
local-control browser exposure.

The remaining design choices resolve as follows:

- Add a minimal `browser.open_url` creation route in `.02` because the task
  cannot prove "Browser pane opens a URL" without one.
- Use `about:blank` as the empty/new pane state.
- Create `IbudoBrowserRuntime` now, because WebKit view/profile lifetime is a
  runtime concern distinct from app shell rendering and pane state.
- Keep URL/profile/title intent in pane context and keep WKWebView, delegates,
  observers, loading state tasks, and WebKit storage ownership in browser
  runtime.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md` for `browser.01` through
  `browser.04`, `ports.01`, and pane task sequencing.
- `docs/specs/2026-06-02-ibudo-task-completion.md` for completed browser policy,
  panes, restore, terminal context, composer, file preview, and ports work.
- `docs/specs/2026-07-06-ibudo-browser-01-design.md`.
- `docs/specs/2026-07-07-ibudo-ports-01-design.md` and completion evidence.
- `docs/specs/2026-06-02-ibudo-pane-and-context-contract-design.md`.
- `docs/specs/2026-06-02-ibudo-storage-and-restore-contract-design.md`.
- `docs/architecture-decisions/04-pane-content-lifecycle.md`,
  `05-command-and-action-registry.md`,
  `14-app-shell-and-navigation-architecture.md`,
  `15-workspace-tab-and-pane-operations-architecture.md`,
  `17-composer-and-bottom-drawer-architecture.md`, and
  `23-testing-strategy.md`.
- Completed specs and current source for file preview `.02`, pane operations,
  restore planning, session payload projection, `PaneContentRenderer`,
  `WorkspaceTabStore`, `RuntimeLaunchBootstrap`, and module boundaries.
- Local references under
  `Documents/{zed,warp,muxy,cmux,macterm,t3code,ghostty}`. The directly useful
  browser lessons came from `cmux`, `muxy`, and `t3code`: keep URL intent
  separate from WebView lifetime, mirror WebKit metadata into native state,
  explicitly release WebViews on pane close, make profile/data-store selection a
  WebView construction boundary, and leave local-port URL routing to a later
  workflow.

## Decision

Implement `browser.02` as a native-owned browser pane backed by an
`IbudoBrowserRuntime` WKWebView host:

```text
browser.open_url(url)
  -> normalize and validate top-level URL input
  -> create or focus browser pane in the selected workspace tab
  -> attach BrowserPaneContext to PaneContentRecord
  -> lazily create BrowserRuntimeHandle when the pane is visible or focused
  -> WKWebView loads URL with the selected BrowserProfileID data store
  -> WebKit URL/title/loading/navigation metadata mirrors into pane context
  -> pane close stops loading, detaches delegates/observers, and releases WKWebView
```

The browser pane owns durable URL/profile/title intent. The runtime owns
WKWebView, WebKit delegates, navigation history, progress, observers, and
profile data-store handles. SwiftUI and Bonsplit only host runtime-owned native
content; incidental view churn must not recreate or destroy WKWebView.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Create `IbudoBrowserRuntime` and integrate it through pane context, session payloads, and renderer injection | Selected | Matches `browser.01`, keeps WebKit out of app shell state, and gives pane close a clear runtime teardown owner. |
| Keep browser host directly in `Ibudo` app target | Rejected | Shorter initially, but mixes WebKit lifetime/profile concerns into app assembly and makes future browser actions harder to isolate. |
| Put WKWebView inside `IbudoAppShell` | Rejected | App shell is a renderer and layout host. It must not own browser profile storage, delegates, or navigation policy. |
| Implement all reserved browser actions now | Rejected | `browser.03` owns back, forward, reload, copy URL, focus webview, open externally, and action availability polish. |
| Wait for `browser.03` to create browser panes | Rejected | `browser.02` has an explicit exit criterion that a browser pane opens a URL. |

## Scope

Included:

- Add `BrowserProfileID`, `BrowserPaneContext`, URL normalization/policy value
  types, and bounded display metadata in `IbudoCore`.
- Add `browserContext` to `PaneContentRecord` as a sibling to terminal, SSH, and
  file-preview contexts.
- Add `IbudoBrowserRuntime` target/module with WKWebView host, profile data-store
  lookup, navigation delegates, title/URL/loading observation, and close cleanup.
- Update `project.yml` and module-boundary descriptors for the new
  `IbudoBrowserRuntime` target/module.
- Add `BrowserRuntimeStore` or equivalent runtime owner keyed by
  `PaneContentID`.
- Extend `PaneContentRenderer` with a browser render path, separate from terminal
  and file-preview render paths.
- Add a basic in-pane address field and loading/title display sufficient for URL
  entry, validation feedback, and title tracking.
- Implement a minimal `browser.open_url` command/menu/palette route for creating
  a browser pane from explicit URL input.
- Implement address navigation inside a browser pane using the same URL policy.
- Update session payload projection and restore planning so valid browser panes
  persist and restore URL/profile intent.
- Lazy-create WKWebView for visible or focused browser panes; hidden restored
  panes keep native intent until first display or explicit focus.
- Keep browser panes non-terminal-like: no cwd, no terminal context, no composer
  retargeting, no file tree/Git retargeting.
- Record focused diagnostics/traces for open, navigate, restore, metadata update,
  load failure, stale update, and close release without logging secrets or full
  URLs.
- Add focused tests and runtime smoke evidence for WKWebView load, title update,
  URL update, close release, restore, and non-terminal focus behavior.

Excluded:

- Browser back, forward, reload, stop, copy URL, focus webview, focus address bar,
  open externally, and devtools action family beyond the minimal creation route.
- Browser local-control allowlist entries.
- DOM automation, screenshots, eval, click, type, fill, wait, cookies APIs,
  storage APIs, extension APIs, native JS bridges, or injected page scripts.
- Downloads UI, bookmarks, history UI, tabs inside a browser pane, popup manager,
  custom permission prompts, credential UI, or custom TLS bypass UI.
- Port-to-browser flow, stale-port feedback, port URL construction, or automatic
  opening of detected ports.
- PR/GitHub browser handoff or embedded PR review flows.
- Terminal URL detection, file path opening, `file://` browsing, Quick Look
  previews, or file tree behavior.
- Remote loopback rewriting, SSH browser proxying, tunnels, or remote browser
  capability work.
- Browser settings UI, named profile management UI, profile deletion/import/export,
  private profiles, or per-workspace/per-remote profiles.

## Route Through Completed Work

- Use `browser.01` as the policy source for URL classes, profile ownership,
  external handoff defaults, popup/permission/download safety, and downstream
  routing.
- Use the accepted `browser.01` target/module boundary: creating
  `IbudoBrowserRuntime` requires same-task `project.yml` and module-boundary
  descriptor updates.
- Use completed pane identity and Bonsplit split-tree runtime for pane placement,
  movement, close, focus, and layout persistence.
- Use `WorkspaceTabStore` as the owner of browser pane records and focus state.
- Use existing action registry/dispatcher only for the minimal
  `browser.open_url` creation route. Keep all other browser action handlers for
  `browser.03`.
- Use storage/restore payload rows and `SessionRestorePlanner`; do not create new
  storage tables for browser runtime state.
- Use existing pane lifecycle trace category and browser diagnostics category.
- Use completed terminal-context rules: browser focus updates selected pane only
  and leaves `lastFocusedTerminalLikePaneContentID` unchanged.
- Use `ports.01` only as context for what not to do. Browser `.02` must not read
  local-port snapshots or construct URLs from port facts.

## Context Model

Add pure pane context in `IbudoCore`:

```text
BrowserProfileID
  rawValue

BrowserPaneContext
  currentURL
  profileID
  title
  lastCommittedURL
  isLoading
  estimatedProgress
  canGoBack
  canGoForward
  lastError
```

Rules:

- `profileID` defaults to `default`.
- `currentURL` is the user-visible top-level URL intent. A new empty browser pane
  uses `about:blank`.
- `lastCommittedURL` is the last successful main-frame URL reported by WebKit.
- `title` is display metadata, not routing authority.
- `isLoading`, `estimatedProgress`, `canGoBack`, and `canGoForward` are runtime
  metadata mirrored into native state for UI/action availability. Durable restore
  may omit them or persist only safe fallback values.
- `lastError` is bounded diagnostic/display metadata and is not the source of
  restore truth.
- `titleOverride` remains the pane-level user override and wins over page title.
- Browser effective title precedence is `titleOverride`, page title, URL host,
  URL string, fallback pane title.
- Browser panes never populate terminal, SSH terminal, file-preview, changes, or
  captured-panel context fields.

## URL Policy

Top-level browser input must normalize before it reaches WKWebView:

| Input | Result |
| --- | --- |
| Absolute `https://...` | Load when syntactically valid. |
| Absolute `http://...` | Load when syntactically valid. |
| `about:blank` | Load as empty/new pane state only. |
| `localhost`, `127.0.0.1`, `[::1]`, or loopback host with optional port | Normalize to `http://...`. |
| Host-like input with a dot and no scheme | Normalize to `https://...`. |
| Relative path, absolute local path, `file://`, malformed input, or search terms | Deny with visible validation. |
| `javascript:`, `data:`, `blob:`, and Ibudo-internal schemes | Deny as user/action top-level input. |
| `mailto:`, `tel:`, or app-external custom schemes | Do not embed; route through the typed external opener. |

Rules:

- No search-engine fallback in `.02`.
- No remote `localhost` inference or loopback rewriting.
- No scheme upgrade/downgrade after explicit user input.
- WebKit subresources may use schemes WebKit allows; this policy only gates
  user/action main-frame navigation.
- Query strings and fragments may be loaded, but diagnostics must strip them.
- External-scheme handoff in `.02` uses the typed external opener from
  `browser.01`; user-invoked toolbar/menu/palette `browser.open_externally`
  remains `browser.03`.

## Creation And Navigation

`.02` includes one minimal creation route:

```text
Open Browser...
  -> URL prompt or command payload
  -> browser.open_url(url)
  -> create browser pane in selected workspace tab
  -> append to selected split slot and focus it
```

Rules:

- `browser.open_url` requires a selected workspace tab and a valid normalized URL.
- It may accept optional target tab/pane placement and profile inputs only when
  they use existing stable workspace tab and pane IDs.
- If a focused browser pane already exists and the call explicitly targets it,
  navigate that pane instead of creating a duplicate.
- Without an explicit target, create a new browser pane in the selected split
  slot. Browser `.03` may later add richer placement controls.
- Address-field navigation mutates the existing browser pane context and loads
  through its runtime handle.
- Invalid URL input keeps the pane open and shows bounded validation feedback.
- Routine navigation does not create Activity Events; failures and recoveries may
  trace and display diagnostics.

## Runtime And Rendering

`IbudoBrowserRuntime` owns WebKit lifetime:

```text
BrowserRuntimeStore
  BrowserRuntimeHandle[paneContentID]

BrowserRuntimeHandle
  WKWebView
  WKWebViewConfiguration
  WKWebsiteDataStore for profileID
  navigation delegates
  observers
  close/destroy lifecycle
```

Rules:

- Create a handle only when a browser pane becomes visible/focused or when tests
  explicitly request eager loading.
- Reuse the handle while the pane remains alive, including Bonsplit tab switches,
  pane moves, and SwiftUI view updates.
- Hide/unfocus hidden browser views without destroying them.
- Stop loading and release WKWebView when the pane content closes or is removed
  from all workspace tabs.
- Do not reuse a WKWebView across different `profileID` values.
- If a profile store cannot be prepared, keep the pane as a recoverable browser
  failure state and record sanitized diagnostics.
- Scripted popups are denied. `target=_blank` and new-window requests are not
  embedded in `.02`; route them through the typed external opener unless a later
  task adds explicit new-browser-pane behavior.
- External handoff may visibly fail only when the typed external opener declines
  or fails.
- Permission prompts remain denied or WebKit-default-denied.
- No native JS bridge is installed.

Rendering changes:

- Add `renderBrowser` to `PaneContentRenderer`.
- `BonsplitWorkspaceTabSurface.renderContent` routes `.browser` to
  `renderBrowser`, `.filePreview` to `renderFilePreview`, terminal-like panes to
  the terminal renderer, and other unsupported panes to placeholders.
- Browser pane UI includes a compact address field, loading indicator, page title
  or URL title fallback, and validation/error state.
- Browser UI must not include back/forward/reload/copy/open-external toolbar
  controls in `.02`; those are `browser.03`.

## Persistence And Restore

Replace the empty reserved `SessionPanePayloadV1.browserContext` with a typed
browser payload while preserving decode compatibility for omitted or `null`
older slots.

Persist:

- pane kind `.browser`
- `currentURL`
- `profileID`
- optional bounded `title`
- optional bounded `lastCommittedURL`

Do not persist:

- WKWebView objects
- WebKit back-forward list
- scroll position
- form state
- DOM state
- cookies, local storage, IndexedDB, cache, or HTTP auth state
- loading progress as restore authority
- JavaScript state, downloads, permission decisions, or popup state

Restore:

- Valid restored browser panes become `.browser` `PaneContentRecord`s with
  `BrowserPaneContext`.
- Visible restored browser panes may instantiate WKWebView during startup
  reconciliation.
- Hidden restored browser panes must not instantiate WKWebView until visible or
  focused.
- Invalid, unsupported, malformed, or missing browser context should restore as a
  visible recoverable browser failure when enough pane identity exists; otherwise
  prune according to existing restore diagnostics.
- Restore must not silently convert a browser pane into a terminal, file preview,
  or default profile if the saved profile is unavailable.
- Restored browser panes do not open ports, PRs, terminal links, file paths, or
  remote URLs through special handling.

## Focus And Key Routing

- Focusing a browser pane updates `focusedPaneContentID` and selected pane action
  context.
- Focusing a browser pane does not update
  `lastFocusedTerminalLikePaneContentID`.
- Composer targeting remains terminal/SSH-only.
- Files, Git, and other cwd-dependent panels continue to read the last
  terminal-like context.
- Browser text entry and WKWebView focus must not swallow global app shortcuts
  that the completed key-routing policy reserves for the host app.
- Text-input-like WebKit editing should receive normal text input when the WebView
  is keyboard focused.
- `.02` should verify keyboard focus ownership transitions enough that browser
  typing, address-field typing, pane focus shortcuts, and global menu shortcuts do
  not conflict in the basic flow. Rich browser shortcut remapping remains
  `browser.03` or later.

## Diagnostics

Runtime traces:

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

Allowed diagnostic attributes:

- pane ID
- workspace tab ID
- profile ID
- URL scheme
- URL host
- normalized URL class
- navigation/load result
- diagnostic code
- duration

Diagnostics must not include query strings, fragments, cookies, local storage,
headers, request bodies, form contents, DOM text, page screenshots, auth material,
or full arbitrary URLs.

Activity Events should be reserved for visible failures such as restore failure,
profile unavailable, unsupported URL, or repeated WebKit load failure. Routine
open/navigation success is trace-only.

## Testing

SwiftPM/unit tests:

- `BrowserProfileID` validation and Codable behavior.
- `BrowserPaneContext` title precedence and Codable behavior.
- URL normalization and denial cases, including local paths, malformed input,
  `file`, `javascript`, `data`, `blob`, unsupported schemes, loopback, and
  host-like input.
- `PaneKind.browser` remains non-terminal-like.
- `PaneContentRecord.effectiveTitle` uses browser title/URL fallback without
  changing terminal and file-preview behavior.
- `SessionPanePayloadV1.browserContext` accepts typed payloads and omitted/null
  legacy slots.
- Restore planner accepts valid browser panes and handles invalid browser context
  without dropping unrelated panes.

Component/integration tests:

- `browser.open_url` creates a focused browser pane in the selected workspace tab.
- Address navigation updates pane context and uses the same URL policy.
- Browser focus leaves last terminal-like context unchanged.
- Composer target remains the last valid terminal/SSH pane after browser focus.
- `PaneContentRenderer` routes `.browser` to `renderBrowser`, not placeholder or
  terminal renderer.
- Session snapshot stores browser URL/profile/title intent and not runtime state.
- Restored hidden browser panes defer WKWebView creation until visible/focused.
- Pane close releases the runtime handle and WKWebView.
- Browser diagnostics redact query strings and fragments.

Runtime/manual evidence:

- Open Browser with `https://example.com` or a local static test page and verify
  WKWebView loads.
- Navigate from the address field and verify URL and title metadata update.
- Focus browser, then Files/Git/composer surfaces, and verify cwd-dependent
  context remains anchored to the prior terminal-like pane.
- Close the browser pane and verify runtime release trace.
- Relaunch with a saved browser pane and verify restore loads visible panes and
  defers hidden panes.

## Acceptance Mapping

Catalog exit criteria:

- Browser pane opens a URL.
  - Satisfied by `browser.open_url`, address navigation, URL policy tests, and
    runtime load smoke evidence.
- Navigation updates URL and title metadata.
  - Satisfied by WebKit observation into `BrowserPaneContext`, title precedence,
    and metadata update tests.
- Pane close releases the web view.
  - Satisfied by `BrowserRuntimeStore` teardown and close-release tests/traces.
- Browser pane does not retarget cwd-dependent panels.
  - Satisfied by non-terminal focus, composer/terminal-context tests, and no cwd
    fields in browser action context.

## Downstream Routing

`browser.03` still owns:

- browser back, forward, reload, stop, copy URL, focus webview, focus address bar,
  open externally, and devtools actions
- browser action availability outside/inside browser context
- shortcuts, toolbar buttons, menus, and palette rows for the browser action family
- richer browser key handling
- any local-control policy change, if a later task explicitly allows it

`browser.04` still owns:

- opening detected local ports in browser panes or system browser
- URL construction from `ports.01` facts
- stale/unavailable port feedback
- remote localhost and tunnel policy boundaries

`git-changes.09` still owns:

- PR/GitHub browser handoff policy and settings
- embedded-vs-system browser choices for PR workflows
- PR review/comment surfaces

## Done Boundary

`browser.02` is done when the first WKWebView browser pane can be created,
loaded, navigated by URL, titled from WebKit metadata, restored from durable
intent, kept non-terminal-like, and released on close with automated evidence.

It is not done by adding placeholders, policy-only contracts, a global browser
window, browser automation, or port/PR workflows.
