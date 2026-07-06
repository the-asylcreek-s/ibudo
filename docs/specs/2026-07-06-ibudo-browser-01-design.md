# Ibudo Browser 01 Design

Date: 2026-07-06
Task: `browser.01: Browser Pane Policy`
Status: Accepted
Completion artifact: This accepted spec serves as the `browser.01` completion document.

## Brainstorm Result

No unanswered product questions remain after reading the catalog, completed-task tracker, architecture contracts, pane/context contracts, storage/restore contracts, command registry contracts, current code seams, and local browser references.

This task should produce the browser policy boundary. It should not build the WKWebView pane, browser toolbar, browser action handlers, port-to-browser workflow, PR browser workflow, or browser automation.

## Scope

`browser.01` defines:

- Browser pane context ownership.
- Browser profile identity and storage ownership.
- Top-level URL loading and external handoff policy.
- Restore granularity for browser panes.
- Browser action names and availability scope, even though handlers are deferred.
- Safety defaults for popups, downloads, permissions, diagnostics, and local-control exposure.
- Downstream routing for `browser.02`, `browser.03`, `browser.04`, and `git-changes.09`.

`browser.01` does not define or implement:

- A WKWebView host.
- Browser toolbar UI.
- WebKit delegates.
- Browser action dispatch handlers.
- Browser local-control allowlist entries.
- DOM automation, screenshots, eval, click/type/fill APIs, cookies APIs, storage APIs, downloads UI, bookmarks, history UI, or extension APIs.
- Terminal URL detection.
- Remote browser proxying or remote loopback rewriting.
- PR review panes, PR comments, or PR submission flows.

## Existing Routing

Completed tasks this policy routes through:

- `architecture-contracts.01`: native shell and product state own browser intent.
- `app-shell.03`: module boundaries already name future browser runtime ownership.
- `panes-layout.01-.04`: browser is pane content with stable pane identity and lifecycle.
- `workspace.01-.02`: browser panes live inside workspace tabs.
- `storage-restore.02-.03`: restore preserves intent, not runtime process objects.
- `command-system.01-.05`: actions are registry-owned and local-control exposure is explicit.
- `terminal-context.02-.05`: browser focus must not retarget cwd-dependent panels.
- `file-preview.01-.02`: file preview is a separate pane kind and must not become browser policy.
- `composer.01`: initial composer target remains terminal-like; browser text targeting is deferred.

Current code already has:

- `PaneKind.browser`, and browser is non-terminal-like.
- Browser diagnostics/activity categories.
- A reserved `browserContext` session payload slot.
- A future `IbudoBrowserRuntime` module descriptor.

Current code does not have:

- `BrowserPaneContext`.
- Browser profile contracts.
- WKWebView hosting.
- Browser restore planning.
- Browser action descriptors.
- Browser local-control policy.

## Selected Approach

Use a native-owned browser pane contract:

```text
PaneContentRecord(.browser)
  owns BrowserPaneContext
  stores BrowserProfileID and current URL intent
  exposes title/loading/navigation state to native UI
  never owns cookies, local storage, WebKit caches, or DOM state

BrowserRuntimeHandle
  owns WKWebView after browser.02
  owns transient navigation history/loading progress
  reports URL/title/loading changes back to native state
  is kept alive while the pane is alive and released on pane close
```

Rejected approaches:

- Building WKWebView in `browser.01`: this belongs to `browser.02`.
- Copying cmux/muxy browser automation: too broad for the policy task and explicitly outside current command-system scope.
- Treating browser panes as terminal context: this would break cwd panel routing and composer targeting.
- Letting WebKit state be the source of truth for restore: restore must use native session intent.

## Browser Pane Context

Add a pure native browser context in the implementation task:

```swift
struct BrowserPaneContext: Codable, Equatable, Sendable {
  var currentURL: URL
  var profileID: BrowserProfileID
  var title: String?
  var lastCommittedURL: URL?
  var isLoading: Bool
  var canGoBack: Bool
  var canGoForward: Bool
}
```

Policy:

- `currentURL` is the user-visible URL intent for the pane.
- `lastCommittedURL` is the last successful main-frame URL reported by WebKit.
- `title` is page-provided display state, not authority for routing or restore.
- `isLoading`, `canGoBack`, and `canGoForward` are transient UI state and may be omitted from durable session payloads.
- `titleOverride` remains a pane-level user override and wins over page title.
- Display title precedence is `titleOverride`, page title, URL host, URL string, fallback pane title.
- Browser panes remain non-terminal-like: no cwd, no terminal identity, no terminal metadata, no composer retargeting, and no terminal action availability.

## Profile Policy

Use an app-scoped browser profile model:

```swift
struct BrowserProfileID: Codable, Hashable, Sendable {
  var rawValue: String
}
```

Rules:

- The default profile ID is `default`.
- `default` is global to the Ibudo user profile, not scoped per workspace or per remote host.
- Named profiles are app-level browser profiles with deterministic IDs.
- A browser pane stores its selected `profileID`.
- WebKit owns cookies, local storage, IndexedDB, cache, and HTTP auth state.
- SQLite may store profile metadata, pane profile selection, and restore intent only.
- Resetting session restore must not delete browser profile data.
- Private, ephemeral, per-workspace, per-remote-host, import/export, and profile deletion flows are deferred.
- A profile switch requires a new WKWebView because WebKit data stores cannot be changed safely in-place.
- If a restored named profile is unavailable, do not silently fall back to `default`; show a recoverable browser restore state and log a sanitized browser diagnostic.

## URL Loading Policy

Browser pane top-level navigation is strict:

| URL class | Embedded browser policy | External policy |
| --- | --- | --- |
| `https` | Allowed | Allowed |
| `http` | Allowed | Allowed |
| `about:blank` | Allowed for empty/new pane state only | Not handed off |
| `mailto`, `tel`, app-external custom schemes | Not embedded | Open through typed external opener |
| Ibudo-internal schemes | Route internally, not through browser | Not handed off as web URLs |
| `file` | Not embedded by browser pane | Route through file preview or system default app policy |
| `javascript`, `data`, `blob` | Not accepted as user/action top-level URLs | Denied |
| Relative or malformed input | Denied with visible validation | Not handed off |

Additional rules:

- `http` remains allowed because local development previews depend on it.
- Address-bar normalization belongs to `browser.02`; it must normalize plain host input before applying this policy.
- Browser subresources may use schemes WebKit supports; the table applies to user/action main-frame navigation.
- Terminal-detected paths and `file://` links are not browser pane inputs by default.
- `localhost` means the user's Mac unless a later SSH/port-forwarding task explicitly maps a remote port to a local URL.
- Do not rewrite `https` or `wss` loopback URLs for remote contexts because certificate and SNI semantics change.

## Restore Policy

Persist browser intent, not live WebKit state.

Durable browser session payload should include:

- `currentURL`.
- `profileID`.
- Optional `title` as display fallback.
- Optional `lastCommittedURL` for diagnostics/display.

Durable browser session payload should not include:

- WKWebView objects.
- Back-forward history.
- Scroll position.
- Form state.
- DOM state.
- Cookies, local storage, IndexedDB, cache, or HTTP auth data.
- Loading progress.

Restore behavior:

- Restored browser panes become browser pane records with `BrowserPaneContext`.
- Visible restored browser panes may instantiate WKWebView immediately.
- Hidden restored browser panes should defer WKWebView creation until first display or explicit user focus.
- Close releases the browser runtime handle and the WKWebView.
- Restore failures must be visible and recoverable; they must not retarget the pane to a terminal, file preview, or default browser profile silently.

## External Opening Policy

All browser handoff goes through one typed external opener:

```text
ExternalURLOpener.open(url, source, disposition)
```

`source` examples:

- `browserPane(paneContentID)`
- `portsPanel`
- `gitPanel`
- `terminalDetectedLink`
- `filePreview`

`disposition` examples:

- `embeddedPreferred`
- `systemBrowser`
- `systemDefaultApp`
- `copyOnly`
- `denied`

Defaults:

- Browser pane `open externally` opens the current `http` or `https` URL in the system default browser.
- Local port workflows should use `embeddedPreferred` once `browser.04` exists.
- PR/GitHub workflows should default to `systemBrowser` until `git-changes.09` introduces an explicit user setting for embedded vs system browser.
- Unsupported external schemes should fail visibly if `NSWorkspace` declines them.
- Denied URLs should be copyable from UI only when doing so does not imply execution.

Diagnostics for external handoff must record source, disposition, scheme, host, and result. Query strings and fragments must be stripped from diagnostics/activity metadata.

## Popup, Permission, And Download Policy

Default safety policy:

- Scripted popups are denied.
- `target=_blank` and new-window requests open externally unless a later task adds explicit new-browser-pane behavior.
- OAuth or login popups are not special-cased in `browser.01`; users can use system browser handoff.
- Camera, microphone, geolocation, notification, and file-picker permissions are denied or left at WebKit default deny until an explicit permission task exists.
- JavaScript dialogs may use WebKit defaults only if they are scoped to the browser pane and cannot dispatch native app actions.
- TLS failures surface as WebKit load failures; no bypass UI is defined here.
- No custom download manager is defined here.
- Browser pages cannot call native actions through an injected bridge in `browser.01` or `browser.02`.

## Action Policy

Reserve browser action IDs now. Implement handlers in `browser.03` unless noted.

| Action ID | Context | Effect | Local control |
| --- | --- | --- | --- |
| `browser.open_url` | Workspace tab | Open URL in a browser pane using explicit placement/profile inputs | Not allowed by default |
| `browser.navigate` | Browser pane | Navigate focused/targeted browser pane to URL | Not allowed by default |
| `browser.back` | Browser pane | Go back when `canGoBack` | Not allowed by default |
| `browser.forward` | Browser pane | Go forward when `canGoForward` | Not allowed by default |
| `browser.reload` | Browser pane | Reload current page | Not allowed by default |
| `browser.stop` | Browser pane | Stop current load | Not allowed by default |
| `browser.copy_url` | Browser pane | Copy current URL string | Not allowed by default |
| `browser.focus_webview` | Browser pane | Move focus into WKWebView | Not allowed by default |
| `browser.focus_address_bar` | Browser pane | Move focus to address field | Not allowed by default |
| `browser.open_externally` | Browser pane | Open current URL through external opener | Not allowed by default |
| `browser.open_devtools` | Browser pane | Open WebKit inspector when supported | Not allowed by default and may stay unavailable |

Rules:

- Browser actions use `ActionRegistry` and `ActionDispatcher`.
- Browser actions are hidden or disabled outside a focused or explicitly targeted browser pane, except `browser.open_url`.
- `browser.open_url` must resolve stable workspace tab and pane placement inputs; it must not mutate private pane state directly.
- Registering a browser action does not expose it to local control.
- Local-control exposure requires a later explicit allowlist task with target freshness and permission policy.
- Browser automation actions such as eval, screenshot, click, type, fill, wait, cookies, and storage are not part of this task or `browser.03`.

## Module Boundary

Expected implementation ownership:

- `IbudoCore`: `BrowserPaneContext`, `BrowserProfileID`, URL policy value contracts.
- `IbudoPaneRuntime`: pane record integration, title projection, non-terminal focus behavior.
- `IbudoStorage`/app session payloads: browser context persistence and restore planning.
- `IbudoCommands`: browser action descriptors and contexts in `browser.03`.
- Future `IbudoBrowserRuntime` or a deliberately scoped app runtime module: WKWebView host, profile data-store lookup, delegates, and browser runtime handle.
- `IbudoAppShell`: render browser panes through injected renderer hooks, not direct WebKit ownership.
- `IbudoDiagnostics`: browser activity and diagnostics using existing browser categories.

If `browser.02` creates a new target, update `project.yml` and module-boundary descriptors in the same task.

## Downstream Task Routing

`browser.02: Basic Browser Pane`

- Add `BrowserPaneContext`.
- Replace the empty session browser context with a typed payload while preserving decode compatibility for omitted/null older slots.
- Create the WKWebView host/runtime.
- Implement URL/title/loading updates.
- Implement address navigation using this URL policy.
- Implement lazy restore for hidden panes.
- Keep browser focus non-terminal.
- Keep browser pane close releasing WKWebView.

`browser.03: Browser Pane Actions`

- Register browser action descriptors.
- Add browser action category/context as needed.
- Wire actions through `ActionDispatcher`.
- Keep actions hidden/disabled outside browser context.
- Keep local-control allowlist empty unless a later task explicitly extends it.

`browser.04: Port To Browser Workflow`

- Use `embeddedPreferred` for local `http` and `https` port URLs.
- Do not assume remote `localhost` means the Mac.
- Do not rewrite `https` or `wss` remote loopback URLs without an explicit tunnel/certificate policy.

`git-changes.09: GitHub PR Browser Handoff`

- Keep PR list and PR workflow in Git panel.
- Use system browser by default until an explicit setting selects embedded browser panes.
- Use `browser.open_url` only for supported `http`/`https` provider URLs.
- Do not model PR review/comment submission as browser policy.

## Acceptance Mapping

Catalog exit criteria:

- Browser pane owns URL, profile ID, and title.
  - Satisfied by `BrowserPaneContext` and title precedence policy.
- Browser contexts are scoped and documented.
  - Satisfied by app-scoped `BrowserProfileID`, profile storage rules, and non-terminal focus rules.
- External opening policy is explicit.
  - Satisfied by typed external opener, URL class table, and caller defaults.
- Browser actions are listed even if deferred.
  - Satisfied by the reserved `browser.*` action table.

## Verification Plan

For this docs-only task:

- Run markdown/diff whitespace checks on the new spec.
- Scan for unresolved placeholders.

For later implementation tasks:

- Add SwiftPM contract tests for URL policy, profile ID validation, `BrowserPaneContext` coding, title precedence, and session payload compatibility.
- Add component tests for browser restore planning, non-terminal focus behavior, and browser action availability.
- Add app/runtime tests or manual evidence for WKWebView load, title update, navigation state, external open, close release, and lazy restore.
- Do not add browser local-control tests until a task explicitly exposes browser actions to local control.
