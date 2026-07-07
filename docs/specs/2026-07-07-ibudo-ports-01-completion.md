# Ibudo ports.01 Completion

Date: 2026-07-07

Task: `ports.01` Local Port Detection Service

## Confirmed Working

- Added pure local-port contracts in `IbudoCore/Ports/LocalPortContracts.swift`.
- Added service-owned parser, metadata enrichment, process runner, scanner, discovery store, and diagnostics under `IbudoServices/Ports/`.
- Scanner uses `/usr/sbin/lsof -b -w -nP -iTCP -sTCP:LISTEN -Fpcn` and optional `/bin/ps` metadata enrichment.
- Parser covers wildcard, loopback IPv4, loopback IPv6, localhost, interface-bound endpoints, invalid row rejection, malformed all-endpoint failure, NUL-delimited output, and deterministic sorting.
- Scanner reports unavailable executable, spawn failure, command failure, timeout, cancellation, output limit, parse failure, empty no-match, and partial metadata outcomes.
- Discovery store owns refresh identity, generation, coalescing, forced cancellation, stale discard, status reads, last accepted snapshot retention, and safe failure publication.
- Runtime traces expose refresh lifecycle, command failure, partial metadata, cancellation, and stale discard without raw command output, argv, environment, terminal buffers, cookies, or auth material.
- App runtime retains a `LocalPortDiscoveryStore`, injects existing `RuntimeTraceRecorder` into diagnostics, supports explicit refresh, and does not scan on startup.
- Runtime local context annotation keeps local CWD as the local scan root, and SSH remote CWD remains remote-only while preserving SSH connection and capability state for diagnostics.

## Intentionally Deferred

- Ports panel UI, rows, filters, empty states, sidebar wiring, and user verification.
- Browser pane or system browser open actions.
- CLI/local-control port commands.
- Port persistence, SQLite storage, file watchers, polling timers, process management actions, remote scans, SSH `lsof`, port forwarding, and reverse tunnels.

## Verification

Passed:

```sh
swift test --filter IbudoCoreSwiftPMTests
```

Result: passed 149 Swift Testing tests.

```sh
swift test --filter IbudoServicesSwiftPMTests
```

Result: passed 107 Swift Testing tests after fixing a test synchronization race in `LocalPortDiscoveryStoreSwiftPMTests`.

```sh
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapPortsTests
```

Result: passed 4 XCTest tests.

```sh
just build-debug-app
```

Result: build succeeded.

Runtime scanner smoke evidence is covered by `LocalPortScannerSwiftPMTests.realMacOSScannerFindsAndDropsLoopbackListener`, which starts a random loopback TCP listener, verifies the real lsof-backed scanner sees it, closes the listener, and verifies the next scan no longer reports it.

## Boundary Scans

```sh
rg -n "import (SwiftUI|AppKit|WebKit|IbudoAppShell|IbudoCommands|IbudoPaneRuntime|IbudoStorage|IbudoTerminalRuntime)" IbudoServices/Ports --glob '*.swift'
```

Result: no matches.

```sh
rg -n "LocalPort|ports\.|port\.open|port\.kill|portsPanel" IbudoCommands Ibudo/LocalControl IbudoAppShell IbudoStorage --glob '*.swift'
```

Result: no matches.

The plan's optional `Ibudo/Ports` path was not created; the app adapter stayed inside `RuntimeLaunchBootstrap`. The excluded browser/storage/watcher scan was rerun against existing paths:

```sh
rg -n "WKWebView|ExternalURLOpener|BrowserPane|ActionDescriptor|SQLite|GRDB|FSEvent|DispatchSourceFileSystemObject" IbudoCore/Ports IbudoServices/Ports SwiftPMTests/IbudoCoreSwiftPMTests SwiftPMTests/IbudoServicesSwiftPMTests IbudoTests/RuntimeLaunchBootstrapPortsTests.swift --glob '*.swift'
```

Result: no matches.

```sh
rg -n "ssh .*lsof|ssh.*ports|remote.*port|port_forward|port-forward|reverse tunnel" IbudoCore/Ports IbudoServices/Ports SwiftPMTests/IbudoCoreSwiftPMTests SwiftPMTests/IbudoServicesSwiftPMTests IbudoTests/RuntimeLaunchBootstrapPortsTests.swift --glob '*.swift'
```

Result: only remote-context test mentions; no remote scan, port forwarding, or tunnel implementation.

## Review Evidence

- Task 4 spec review: clean.
- Task 4 quality review found hidden safe-failure status; fixed by separating published snapshot state from last accepted snapshot state, then re-reviewed clean.
- Task 5 spec review: clean.
- Task 5 quality review found dropped SSH connection/capability diagnostics; fixed in runtime context mapping, then re-reviewed clean.

## Tracker Scope

Only `ports.01` is complete. `ports.02`, `browser.04`, SSH remote work, CLI/local-control work, storage, and UI tasks remain deferred.
