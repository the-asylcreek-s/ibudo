# Ibudo Browser 03 Design

Date: 2026-07-20
Task: `browser.03: Browser Pane Actions`
Status: Approved

## Brainstorm Result

No material product question remains after reviewing the task catalog, completion
tracker, browser policy, completed browser pane, pane-operation and command
contracts, current browser runtime and tests, Apple WebKit/AppKit APIs, and the
local reference projects.

`browser.03` should add the seven catalog actions—back, forward, reload, open
URL, copy URL, focus WebView, and open externally—plus the user-requested
`browser.focus_address_bar` action already reserved by `browser.01`. Every entry
point should dispatch the same registered action request against a fresh focused
or explicit browser-pane target.

## Goal

Make the existing browser pane operable from its chrome and Ibudo's shared
command surfaces without turning it into a global browser, exposing browser
automation, or bypassing pane identity, action availability, focus, URL safety,
and external-handoff policy.

## Inputs Reviewed

- `browser.03` in the task catalog and completion tracker.
- `docs/specs/2026-07-06-ibudo-browser-01-design.md`.
- `docs/specs/2026-07-07-ibudo-browser-02-design.md` and its completion record.
- The browser search-engine follow-up design and completion record.
- `panes-layout.04`, command/action-registry, keymap, and focus contracts.
- Current `BrowserActionHandlers`, `BrowserOpenURLRuntimeActions`,
  `BrowserRuntimeHandle`, browser pane chrome, action-context projection, menu,
  Root Search, and focused browser tests.
- Apple `WKWebView` navigation/loading APIs, `NSPasteboard`, and `NSWorkspace`.
- cmux browser navigation controls and focused-browser shortcut routing as
  comparison evidence only.

## Decision

Extend the existing browser action family through the current ownership seams:

```text
browser chrome / address submit / shortcut / Root Search / native menu
  -> ActionRequest
  -> ActionRegistry availability and payload validation
  -> ActionDispatcher
  -> fresh stable-pane resolution
  -> BrowserRuntimeCoordinator
  -> BrowserRuntimeHandle / pasteboard / typed external opener / focus coordinator
  -> pane metadata, menu availability, diagnostics, and visible failure state
```

`WKWebView` remains the owner of live navigation history. Ibudo owns action
identity, target resolution, availability, native UI, durable current URL, focus
coordination, external handoff, and diagnostics.

## Scope

In scope:

- Register the six missing catalog actions, add `browser.focus_address_bar`, and
  retain `browser.open_url`.
- Add a browser-pane keymap context.
- Dispatch browser chrome and address submissions through the action registry.
- Expose applicable actions through browser chrome, Root Search, the native View
  menu, and keymaps.
- Resolve focused and explicit browser targets by stable pane identity at
  availability and dispatch time.
- Keep browser navigation state and native-menu availability current as WebKit
  metadata changes.
- Add focused automated and user-owned UI evidence.

Out of scope:

- `browser.stop` and `browser.open_devtools`.
- Hard reload, cache controls, swipe navigation, find-in-page, zoom, history UI,
  bookmarks, downloads, permission UI, popups, profiles, and private browsing.
- DOM automation, JavaScript evaluation, screenshots, click/type/fill commands,
  cookies, storage, or local-control exposure.
- Port-to-browser, GitHub PR, terminal-link, remote-loopback, tunnel, or proxy
  workflows.
- Persisting WebKit back-forward history.
- A new notification or generic action-feedback system.

The reload control remains reload while a page is loading. It does not become a
stop control because stop is outside the catalog boundary.

## Route Through Completed Work

- Keep `browser.01` authoritative for URL classes, current URL, external opening,
  diagnostics privacy, browser profiles, and local-control exclusion.
- Extend the `browser.02` `BrowserRuntimeHandle`; do not create a second WebView
  registry or navigation model.
- Reuse `browser.open_url` for new empty panes and targeted address navigation.
- Route pane chrome through the injected renderer dispatch seam used by other
  pane surfaces.
- Use `panes-layout.04` stable IDs, captured command context, request-aware
  availability, Root Search, native menu, and exactly-once shortcut routing.
- Use the current focus coordinator and verified AppKit responder contract for
  `browser.focus_webview`.
- Keep browser focus non-terminal-like and preserve the last terminal-like target.

## Action Contract

| Action ID | Context | Availability | Effect |
| --- | --- | --- | --- |
| `browser.open_url` | Workspace tab | A valid explicit or captured workspace tab exists | With no URL, create and focus an empty browser pane. With a URL, use the existing search/URL resolver. With `pane_id`, navigate that browser pane instead of creating another pane. |
| `browser.back` | Browser pane | Target and live runtime exist and `canGoBack` is true | Ask the target WebView to traverse one item backward. |
| `browser.forward` | Browser pane | Target and live runtime exist and `canGoForward` is true | Ask the target WebView to traverse one item forward. |
| `browser.reload` | Browser pane | Target and live runtime have a current embedded page | Reload the current page using normal WebKit cache semantics. |
| `browser.copy_url` | Browser pane | Target has a current URL | Copy the exact current URL string to the general pasteboard. |
| `browser.focus_webview` | Browser pane | Target runtime is installed in the intended window | Move keyboard focus to that pane's WebView through the existing pane/focus ownership path. |
| `browser.focus_address_bar` | Browser pane | Target address field is installed in the intended window | Move keyboard focus to the pane's address field and select its full contents. |
| `browser.open_externally` | Browser pane | Target has a current `http` or `https` URL | Open the current URL through the typed external opener using system-browser disposition. |

All pane-scoped actions accept optional `pane_id` and `workspace_tab_id` string
payloads. They have no confirmation prompt.

Side effects:

- `browser.open_url`, back, forward, and reload may update session URL/title
  intent through normal WebKit metadata and are marked session-mutating.
- Copy URL and open externally are marked external-state mutations.
- Focus WebView and Focus Address Bar have no durable or external-state side
  effect.

The browser local-control allowlist remains empty.

## Target And Freshness Rules

Pane-scoped browser actions resolve their target in this order:

1. A valid explicit `pane_id`.
2. The captured `keyboardOwnerPane` when it is a browser pane.

They must not fall back to the selected pane, delivery target, or last
terminal-like pane. This keeps browser actions unavailable when another surface
owns keyboard focus.

An explicit request from browser chrome or the address field includes both the
rendered pane ID and workspace-tab ID. A palette or shortcut request may use its
captured browser keyboard owner. Availability and dispatch re-resolve the stable
pane ID against the live workspace store and verify:

- the pane still exists;
- the pane is still a browser pane;
- the owning workspace tab still matches the explicit or captured tab; and
- runtime-dependent actions still have the same live capability.

A stale, moved, closed, wrong-kind, or unavailable target produces a bounded
`ActionUnavailable` result and does not retarget another browser pane.

## Availability And Command Surfaces

Add `BrowserPane` to `KeymapContext`. It is active only when the routed action
context identifies a browser pane as keyboard owner, including the pane-owned
address input. `browser.open_url` remains workspace-tab scoped.

Normal Root Search hides unavailable browser-pane actions. Fixed native menu and
browser-chrome controls remain visible where appropriate but disabled using the
same request-aware evaluator.

Default browser-pane bindings are:

| Shortcut | Action |
| --- | --- |
| `cmd-[` | `browser.back` |
| `cmd-]` | `browser.forward` |
| `cmd-r` | `browser.reload` |
| `cmd-l` | `browser.focus_address_bar` |

The remaining actions are configurable but receive no default shortcut. In
particular, copy URL must not claim `cmd-c`, and focus WebView must not claim a
plain editing or navigation key. Repeating `cmd-l` while the address field is
already focused selects the full address again.

Disabled or unavailable browser shortcuts pass through to the current AppKit or
WebKit responder. Global app shortcuts continue to win only through the existing
keymap and menu-routing contracts.

## Browser Chrome And Menu

Keep the current compact header and address field.

- Place Back, Forward, and Reload as compact icon controls beside the address
  field.
- Place Copy URL, Focus Address Bar, Focus WebView, and Open Externally in a
  compact trailing menu.
- Keep the existing New Browser Pane menu action for payload-free
  `browser.open_url`.
- Add the pane-scoped actions as one Browser section in the native View menu.
- Use the existing action titles and effective shortcut labels.

Every visible control sends an `ActionRequest` with its stable pane/tab payload.
No browser control calls `WKWebView`, `NSPasteboard`, `NSWorkspace`, or pane state
directly.

Submitting the address field sends targeted `browser.open_url` with the raw
input. The existing browser navigation-input resolver remains the single URL and
search boundary. Success updates the field from accepted canonical pane context;
failure leaves the page unchanged and keeps bounded inline feedback.

Back and Forward controls bind to `canGoBack` and `canGoForward`. Metadata changes
must also refresh native-menu availability so menu state does not lag the
WebView.

## Runtime Behavior

Extend the browser runtime protocol and handle with narrow operations for back,
forward, and reload. The concrete WebKit adapter calls `goBack()`, `goForward()`,
and `reload()`; test adapters record those calls.

Navigation operations do not create or restore a hidden runtime merely to run an
action. Missing live runtime is unavailable. WebKit metadata continues to update
the native pane context and persistence through the existing generation and
observer path.

Copy URL reads the freshly resolved pane context, clears the general pasteboard,
and writes one string value. Pasteboard failure returns a browser-domain action
failure.

Open Externally reuses the typed external opener. It sends the current `http` or
`https` URL with system-browser disposition. A declined handoff returns
`browser_external_open_failed`, records sanitized diagnostics, and places the
existing bounded error in the browser pane so the failure is visible.

Focus WebView first establishes the target browser pane as the pane keyboard
owner, then asks the installed WebView to become first responder. It succeeds
only when AppKit confirms the intended WebView in the intended window as
`firstResponder`. It must not report command dispatch or pane selection alone as
focus success, and it must not add DOM focus bookkeeping.

Focus Address Bar uses a narrow pane-ID keyed renderer endpoint for the installed
address field. It establishes the browser pane as keyboard owner, asks the
intended window to make that field its first responder, and selects the complete
address only after AppKit accepts focus. It must not search the global view tree,
use a process-wide notification, or let a stale renderer registration focus a
field in another pane or window.

## State And Persistence

This task adds no database schema and no new durable browser fields.

- `currentURL`, page title, and committed URL continue through existing browser
  metadata and session projection.
- `canGoBack`, `canGoForward`, loading state, and WebKit history remain transient.
- Back/forward history is not reconstructed after relaunch.
- Copy, focus, and external-open actions do not schedule session writes on
  success.

## Failure And Diagnostics

Use distinct bounded diagnostic codes for:

- missing or stale browser target;
- wrong pane kind or workspace-tab mismatch;
- missing browser runtime;
- back/forward capability unavailable;
- missing or unsupported current URL;
- pasteboard write failure;
- external-open decline;
- rejected WebView focus; and
- missing, stale, or rejected address-field focus.

The shared action-dispatch trace records action ID, source, result, workspace-tab
ID, pane ID, and pane kind. Browser runtime traces may record URL scheme, host,
and classification. They must not record full URLs, query strings, fragments,
page content, address input, clipboard contents, or DOM state.

## Verification

Pure command and runtime tests should verify:

- the exact seven catalog action IDs plus `browser.focus_address_bar`, with their
  payload schemas;
- `BrowserPane` context derivation and default shortcut routing;
- hidden/disabled behavior outside browser keyboard context;
- explicit and captured target resolution, including stale, moved, closed, and
  wrong-kind targets;
- back/forward capability transitions and WebKit adapter calls;
- reload availability and call-through;
- exact current-URL copy and pasteboard failure;
- external-open URL/disposition, rejection, and sanitized diagnostics;
- WebView and address-field focus success only after AppKit first-responder
  confirmation;
- browser actions remain excluded from local control; and
- address submission dispatches targeted `browser.open_url` without creating a
  duplicate pane.

Focused component tests should verify registry-to-runtime dispatch, pane metadata
refresh, native-menu availability refresh, browser chrome requests, address
failure feedback, and no regression to browser close/release, restore, search,
terminal-context, or focus behavior.

User-owned UI acceptance should verify:

- Back, Forward, and Reload state and behavior across real page navigation.
- Browser chrome, View menu, palette, and default shortcuts affect only the
  focused browser pane when multiple browser and terminal panes exist.
- Browser actions are hidden or disabled while a terminal, panel, composer,
  modal, or unrelated native input owns focus.
- Copy URL copies the displayed canonical URL.
- Open Externally opens the current page in the system default browser and shows
  failure if the handoff is declined.
- Focus WebView moves typing and navigation keys into page content without
  changing the last terminal-like target.
- `cmd-l` focuses the correct pane's address field, selects the full address, and
  works from both WebView content and the already-focused address field.
- Address submission still supports configured search, URL normalization,
  validation feedback, canonical display, and no duplicate browser pane.

## Acceptance Mapping

- Browser actions dispatch through action registry.
  - Satisfied by registry-owned descriptors, one handler family, and action-only
    browser chrome, address, menu, palette, and shortcut entry points.
- Navigation actions respect focused browser pane.
  - Satisfied by explicit/captured stable pane targeting, live re-resolution,
    strict workspace-tab validation, and no selected-pane fallback.
- Unavailable browser actions are hidden or disabled outside browser context.
  - Satisfied by the browser keymap context, request-aware availability, hidden
    Root Search rows, and disabled fixed controls/menu items.

## Done Boundary

`browser.03` is complete when the seven catalog actions and the user-requested
Focus Address Bar action use the shared registry and dispatcher, operate only on
a fresh focused or explicit browser pane, expose consistent availability across
browser chrome and command surfaces, and have automated plus user-owned UI
evidence.

It is not complete by calling WebKit directly from buttons, using selected pane
as a fallback when another surface owns focus, registering deferred browser
actions, exposing browser actions to local control, or adding browser automation.
