# Ibudo Browser Search Engine Follow-up Design

Date: 2026-07-20

Status: Approved

Follow-up to: `browser.02: Basic Browser Pane`

## Brainstorm Result

Browser panes should accept ordinary search text anywhere they currently accept
a user-entered browser address. DuckDuckGo is the default search engine. Google
is the only alternative.

This is a narrow input-resolution follow-up to the completed browser pane. It
does not add browser profiles, history or remote suggestions, custom search
providers, or the broader `browser.03` action family.

## Inputs Reviewed

- `docs/specs/2026-06-02-ibudo-task-catalog.md`.
- `docs/specs/2026-06-02-ibudo-task-completion.md`.
- `docs/specs/2026-07-06-ibudo-browser-01-design.md`.
- `docs/specs/2026-07-07-ibudo-browser-02-design.md`.
- `docs/specs/2026-07-07-ibudo-browser-02-completion.md`.
- `docs/architecture-decisions/11-settings-config-and-theme-architecture.md`.
- Current browser URL policy, pane view model, browser pane chrome,
  `browser.open_url` action path, configuration loader, session projection,
  restore, and diagnostics code.
- Local cmux search-engine settings, search URL construction, and omnibar input
  resolution.
- Apple Foundation URL construction guidance.

## Existing Behavior

`BrowserURLPolicy` is the shared normalization and safety boundary for typed,
action-provided, and restored browser URLs. It currently:

- loads valid `http` and `https` URLs;
- normalizes loopback and host-like inputs;
- hands external schemes to the typed external opener;
- denies local paths, local file URLs, unsafe schemes, internal schemes, and
  malformed explicit URLs;
- denies plain text as a search term;
- treats all whitespace-bearing input as malformed before URL classification.

The in-pane address field and `browser.open_url` both use this policy. The
accepted `browser.02` design intentionally excluded search-engine fallback.

Once an input becomes an allowed HTTPS URL, the existing browser runtime,
navigation, pane context, persistence, restore, and diagnostics paths already
handle it. Search does not require a new WebKit or pane-lifecycle path.

## Decision

Add one browser navigation input resolver above `BrowserURLPolicy`:

```text
user-entered browser input
  -> trim input
  -> preserve existing URL normalization and safety decisions
  -> ordinary text becomes a search URL for the configured engine
  -> generated HTTPS URL returns through the existing embedded-load path
```

Use the resolver from both:

- the browser pane address field; and
- the existing `browser.open_url` creation and targeted-navigation route.

DuckDuckGo is the default engine. Google is the only alternative. The engine is
an app-global Ibudo setting, not a pane, workspace, browser-profile, or WebKit
profile property.

## Approaches Considered

| Approach | Result | Reason |
| --- | --- | --- |
| Closed DuckDuckGo/Google engine value with shared input resolver | Selected | Supports the required default and one alternative while keeping URL safety, configuration, and dispatch behavior explicit. |
| Hard-code DuckDuckGo with no setting | Rejected | Does not provide the requested Google option and would require another behavior change to add it later. |
| Generic provider registry or custom URL templates | Rejected | Adds validation, migration, security, and UI scope without a product need for more than two engines. |

## Search Engine Contract

Add a closed `BrowserSearchEngine` value with exactly two stable raw values:

```text
duckduckgo
google
```

Rules:

- `duckduckgo` is the default.
- `google` is the only alternative.
- The engine owns a trusted HTTPS endpoint and query-item name.
- Callers do not provide URL templates.
- The engine value is extensible as another enum case if a future product
  decision requires one, but this follow-up adds no registry or plugin seam.

Search endpoints:

| Engine | URL |
| --- | --- |
| DuckDuckGo | `https://duckduckgo.com/?q=<query>` |
| Google | `https://www.google.com/search?q=<query>` |

Construct the URL with `URLComponents` and `URLQueryItem`. Do not interpolate,
pre-encode, or manually concatenate the raw query. Unicode, spaces, plus signs,
ampersands, hashes, percent signs, and question marks must remain one query-item
value after encoding.

The generated URL must:

- use `https`;
- use the engine's fixed host and path;
- contain exactly one engine query item for the submitted search text; and
- remain within the existing 2,048-character durable browser URL bound.

An overlong generated URL is rejected visibly as `Search query is too long.`
and does not navigate or mutate pane context.

## Input Resolution

`BrowserNavigationInputResolver` owns typed-input intent. It returns the same
navigation categories already consumed by browser creation and navigation.

Resolution order:

1. Trim leading and trailing whitespace.
2. Empty input retains the existing empty-input denial.
3. Run the existing `BrowserURLPolicy`.
4. Preserve every allowed embedded load, empty-pane result, and external
   handoff unchanged.
5. Convert `.searchTerm` denial into a search URL.
6. Convert whitespace-bearing ordinary text into a search URL only when the
   input does not express an explicit URL scheme or a local/relative path.
7. Preserve every other denial unchanged.

Examples:

| Input | Result |
| --- | --- |
| `swift actors` | Search configured engine. |
| `ibudo` | Search configured engine. |
| `C++ URL encoding & Swift` | Search configured engine as one encoded query value. |
| `example.com/docs` | Existing normalization to `https://example.com/docs`. |
| `localhost:5173` | Existing loopback normalization to HTTP. |
| `https://example.com` | Existing HTTPS load. |
| `mailto:user@example.com` | Existing external handoff. |
| `http://exa mple.com` | Deny as malformed explicit URL; do not search. |
| `https://` | Deny as malformed explicit URL; do not search. |
| `example.com:abc` | Deny as malformed host/port; do not search. |
| `/Users/example/file` | Deny as local path; do not search. |
| `./file`, `../file`, `file:///tmp/file` | Preserve existing path/file denial. |
| `javascript:alert(1)`, `data:...`, `blob:...` | Preserve existing unsafe-scheme denial. |
| `ibudo://internal` | Preserve existing internal-scheme denial. |

The resolver must not use `URL(string:) != nil` as the user-intent test. URL
parsing validates a constructed candidate; it does not decide whether ordinary
text was intended as a host or a search.

## Configuration

Extend the Ibudo TOML model:

```toml
[browser]
default_search_engine = "duckduckgo"
```

Rules:

- Missing configuration uses `duckduckgo`.
- `duckduckgo` and `google` are the only accepted values.
- An invalid value follows the existing config validation and recovery model.
- The setting is read at application bootstrap in this follow-up.
- Changing the file takes effect after application restart; live configuration
  reload remains owned by the deferred settings reload work.
- Do not use `UserDefaults` as a hidden browser setting store.
- Do not infer or scrape Safari's or the system default browser's search-engine
  preference.

The starter config template includes the DuckDuckGo default. A future Settings
surface may edit the same TOML property, but this follow-up adds no settings UI.

## Browser Entry Points

### Pane Address Field

Change the placeholder from `Enter URL` to `Search or enter URL`.

Submitting a query:

- clears prior validation feedback;
- resolves the configured search URL;
- sends the existing embedded-load navigation request; and
- displays the canonical search URL once accepted, matching ordinary address
  submission behavior.

Editing protection remains unchanged: asynchronous page metadata must not
overwrite text while the user is editing the field.

### Open Browser Route

The existing `browser.open_url` action uses the same resolver so creating a
browser pane and navigating an existing pane cannot disagree with the address
field.

Keep the action ID and current `url` payload field for compatibility. The field
now accepts browser navigation input: either a supported URL form or ordinary
search text. This is not a new `browser.search` action and does not expose any
additional browser action through local control.

## Ownership And Data Flow

```text
IbudoConfig.Browser
  owns selected BrowserSearchEngine

BrowserNavigationInputResolver
  owns URL-versus-search intent
  depends on BrowserURLPolicy and BrowserSearchEngine

BrowserPaneViewModel / BrowserOpenURLRuntimeActions
  submit raw input through the resolver

existing browser runtime
  receives only a resolved URL
```

Module ownership:

- `IbudoCore` owns the engine value, trusted URL construction, and pure input
  resolver.
- `IbudoStorage` owns TOML defaults and parsing.
- The `Ibudo` app target injects the configured engine into both browser entry
  points.
- `IbudoBrowserRuntime` remains unaware of search engines and raw queries.

The search engine is not stored in `BrowserPaneContext`. The context stores the
resolved search-result URL through its existing `currentURL` field. Changing
the configured engine affects subsequent submissions only.

## Privacy And Persistence

Search queries are sent only to the selected engine through the resulting HTTPS
navigation.

The resolved search URL follows existing browser persistence policy. Its query
may therefore be present in the durable pane URL just as query parameters are
present for any other restored browser page. This follow-up does not introduce
a separate search-history store.

Diagnostics, traces, activity metadata, and validation errors must not contain
the raw query or full search URL. Existing scheme/host/classification-only
browser diagnostics remain the allowed shape.

No suggestion request is sent while the user types. Search submission performs
only the normal page navigation to the selected engine.

## Failure Behavior

- Empty input keeps the pane unchanged and shows the existing empty-input
  validation.
- Unsafe, internal, file, path, and malformed explicit URL input keeps the pane
  unchanged and shows the existing bounded validation.
- An overlong search URL keeps the pane unchanged and shows the bounded search
  length validation.
- Failure to construct a trusted engine URL fails closed, keeps the pane
  unchanged, and shows `Search is unavailable.`
- Config parse failure follows the existing app configuration recovery path.
- WebKit/network/search-provider failures follow existing browser load failure
  behavior; there is no search-specific retry system.

## Boundaries

- No browser profile changes.
- No per-profile, per-pane, or per-workspace search engine.
- No engines beyond DuckDuckGo and Google.
- No custom provider name, URL template, placeholder syntax, or validation UI.
- No Safari/default-browser search preference import.
- No local or remote search suggestions.
- No new browser history, ranking, autocomplete, or omnibar popup.
- No search shortcut or new action ID.
- No changes to browser back, forward, reload, stop, copy URL, WebView focus,
  external opening, DevTools, or port workflows.
- No browser runtime, WebKit data-store, session schema, or browser profile
  storage changes.
- No live config reload or Settings GUI.

## Verification

Pure automated coverage should prove:

- DuckDuckGo is the config and engine default;
- `google` parses as the only alternative;
- invalid engine values follow existing config failure behavior;
- the starter TOML template emits the DuckDuckGo default;
- both engines construct their exact trusted HTTPS host, path, and query item;
- spaces, Unicode, `+`, `&`, `#`, `%`, and `?` encode as one query value;
- single-word and multiword ordinary text become searches;
- host-like, loopback, explicit HTTP(S), empty-pane, and external handoff inputs
  retain current behavior;
- malformed explicit URLs, malformed ports, paths, files, unsafe schemes, and
  Ibudo schemes remain denied rather than searched;
- overlong generated search URLs do not navigate;
- the pane view model emits the existing load request for a search;
- `browser.open_url` creates or navigates through the same resolved URL;
- switching the configured engine changes subsequent resolutions only;
- browser diagnostic attributes contain the engine host but not the query;
- an ordinary resolved search URL persists and restores as a normal remote-web
  URL.

Focused UI/runtime acceptance should confirm:

- an empty pane says `Search or enter URL`;
- DuckDuckGo receives a submitted query with default configuration;
- Google receives a submitted query when configured;
- the same query behavior works in an existing loaded pane and the Open Browser
  entry point;
- unsafe or malformed explicit input still shows validation without navigation;
- browser focus, pane targeting, session restore, and terminal-context routing
  remain unchanged.

Manual acceptance remains user-owned because it verifies the actual search
provider navigation and browser interaction.
