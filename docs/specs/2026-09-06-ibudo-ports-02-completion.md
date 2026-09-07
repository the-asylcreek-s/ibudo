# Ibudo ports.02 Completion

Date: 2026-09-06
Task: `ports.02` Ports Panel
Status: Complete

## Scope

Local-machine TCP listener rows, initial panel activation and manual refresh,
visible scan/freshness state, Copy URL, and Open in System Browser.
The panel reuses the existing discovery service. HTTP action URLs do not imply
that a detected listener implements HTTP.

Embedded browser-pane opening remains `browser.04` work. Remote ports,
forwarding, process termination, CLI, and persisted scan results are outside this
task. The task catalog is unchanged, including its dependency ambiguity.

## Delivered behavior

- The Ports toggle opens the local-machine panel, closes it on reselection, and
  stores presentation per workspace tab through the existing action path.
- Panel activation and manual refresh use the existing discovery actor. Runtime
  construction does not start a scan. Concurrent panel refreshes are coalesced.
- Rows show port, process name, PID, and bind addresses. The panel prefers the
  `lsof` process name because macOS `ps comm` can truncate executable paths.
- Loading, empty, partial, failure, and stale states have explicit presentation.
  One panel-level "Last checked … ago" timestamp updates without continuous
  background scans or repeated stale labels on rows.
- Copy URL and Open in System Browser revalidate stale listener identity and
  endpoints. Disappeared listeners do not trigger clipboard or browser effects.
- URLs use HTTP, numeric addresses, loopback for wildcard bindings, and bracketed
  IPv6. Discovery now requests `lsof` socket type with `-Fpcnt` so an IPv6-only
  wildcard listener maps to `::1`, rather than an unreachable IPv4 address.
- Copy buttons expose port-specific accessibility names and listener identifiers.

## Automated verification

- `swift test --filter 'LocalPort(URLPolicy|Parser|Scanner)SwiftPMTests'` passed:
  3 URL policy XCTest cases and 29 parser/scanner Swift Testing cases.
- Focused `IbudoUnitTests` for `PortsPanelControllerTests` and
  `AppShellSnippetsPanelTests` passed: 30 tests. Xcode ran serially with coverage
  disabled and the shared `ibudo-dev` DerivedData directory.
- `just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapPortsTests`
  passed: 6 tests, including no startup scan, local/SSH context boundaries,
  injected external opening, and Ports sidebar presentation.
- `just build-debug-app` passed after the final UI adjustments.
- Repository-wide `swiftlint lint --no-cache --only-rule file_length` passed with
  no serious violations. Existing warning-level findings remain accepted.
- `git diff --check` passed.
- Independent spec and code quality reviews passed. The spec review caught the
  IPv6 wildcard metadata loss and activation refresh mismatch; both were fixed.

Logs are retained under `.build/ports-02-*.log` and
`.build/ports-02-acceptance/`. Xcode result bundles use the shared DerivedData
test log directory.

## Live IbudoDebug verification

- Baseline IbudoDebug showed `Port detection pending` when selecting Ports.
- Rebuilt IbudoDebug rendered real listener rows and recognizable process names.
- A disposable IPv4 server on `127.0.0.1:54452` appeared as a Python listener.
  Copy URL produced `http://127.0.0.1:54452`, verified by pasting into Zen's
  address field. Open in System Browser loaded the dedicated acceptance page.
- An IPv6-only wildcard server on port `54742` appeared in the panel. Copy URL
  produced `http://[::1]:54742`, and Open in System Browser loaded its separate
  IPv6 acceptance page in Zen.
- After stopping the IPv4 server, invoking Copy URL on its retained stale row
  refreshed the list, removed the row, and displayed that the listener was no
  longer available.
- Clicking the active Ports toggle closed the sidebar. After stopping the IPv6
  server, reopening Ports refreshed the list and removed that row too. Manual
  refresh also completed successfully.
- Both disposable servers were stopped and their browser tabs closed.

Failure injection and no-listener behavior are covered by automated tests; the
live Mac retained other listeners, so an empty-machine GUI state was not tested.
This is focused Ports verification, not a full application regression run.

## Row presentation follow-up

Rows use their full width: port and process share the first line, addresses and
PID share the second, and Copy URL and direct Open actions align to the right.
Duplicate displayed bind addresses are collapsed. Automatic freshness checks
before actions remain unchanged. The timestamp alone updates on the timer.

The revised layout was rebuilt and visually verified in IbudoDebug after the
five-second freshness threshold. Repository file-length lint and diff checks
passed. No additional logic tests were run for this presentation-only change.

## Copy confirmation expiry and trace verification

Successful copy confirmations dismiss after two seconds. Each new message cancels
the previous dismissal task, so an old confirmation cannot clear a newer error.
Errors remain visible. A regression test failed against the original controller
and passed after the fix; the 8 controller tests and 7 Ports runtime tests passed.
The Debug build, repository file-length lint, and diff check passed. Independent
review found no blockers. Live IbudoDebug showed the confirmation and then removed
it without another action.

Verified actual events in `~/Library/Logs/IbudoDebug/runtime.trace.ndjson`:

- `ports.scan.refresh`: reason, duration, status, listener/process counts and context.
- `browser.external_handoff`: Ports action source, system-browser destination and result.
- `action.dispatch` and `storage.session.write`: sidebar toggle and saved presentation.
- `ports.panel.action`: copy/open outcome, including succeeded, failed, or unavailable.
  The live copy produced `copy_url` / `succeeded`; injected runtime tests verified
  failure and unavailable outcomes as well.

The new action traces contain no clipboard contents or full URLs. Timestamp ticks
and confirmation dismissal do not emit traces. Existing scan diagnostic events
cover command failure, partial metadata, cancellation and discarded scan results.
