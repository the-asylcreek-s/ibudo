# activity-diagnostics.02 Completion Evidence

Date: 2026-06-05

Implemented `activity-diagnostics.02: Runtime Trace And Log Policy`.

## Scope Completed

- Added `IbudoDiagnostics` runtime trace contracts, ID generation, redaction, NDJSON encoding, bounded file writing, and recorder APIs.
- Added local runtime trace files under `~/Library/Logs/Ibudo/runtime.trace.ndjson`.
- Added size rotation, pending queue bounds, retention pruning, and deterministic writer tests.
- Added shared sensitive-data redaction policy in `IbudoCore`, while keeping Activity Event and runtime trace redactors as separate wrappers for their own record shapes.
- Added OSLog-backed lifecycle bridge with runtime trace spans.
- Added startup trace wiring for configuration, storage, runtime, and command routing.
- Added startup Activity Event correlation for configuration diagnostics and storage recovery through shared startup trace context.
- Added action dispatch trace spans and Activity Event correlation through `traceID` and `spanID` for command palette, menu, and shortcut dispatch.
- Added configured runtime trace retention pruning from `storage.runtime_log_retention_days`.
- Added scoped `withSpan` and `withAsyncSpan` recorder helpers.
- Added trace span events for Activity Event append failures.
- Added initial real producer spans for command palette open/search/selection, Activity Event append, command usage writes, and configuration bootstrap.
- Added pane lifecycle, async service, and external operation recorder APIs for future runtime tasks.
- Kept diagnostics panel UI, export archive, CLI diagnostics, notifications, terminal runtime, Git runtime, SSH runtime, and browser runtime out of scope.

## Verification

Focused producer-span verification passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-producer-spans CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeLaunchBootstrapTraceTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests
```

Result: `** TEST SUCCEEDED **`

Focused command-routing verification passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-command-routing-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests
```

Result: `** TEST SUCCEEDED **`

Focused module-boundary verification passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-boundary-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/ModuleBoundaryDescriptorTests
```

Result: `** TEST SUCCEEDED **`

Earlier focused diagnostics/activity/command verification also passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-final-fixes-local CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/RuntimeTraceRecorderTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTraceTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/ActivityLaunchRecorderTests
```

Result: `** TEST SUCCEEDED **`

Full test suite did not complete because the macOS app test host exited before establishing an XCTest connection:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-full-tests CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO
```

Result: `Early unexpected exit, operation never finished bootstrapping`.

Expanded diagnostics/activity/command verification also hit the same pre-XCTest host exit after compiling:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-expanded-tests CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -only-testing:IbudoTests/SensitiveDataRedactionTests -only-testing:IbudoTests/ActivityEventRedactorTests -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/RuntimeTraceContractTests -only-testing:IbudoTests/RuntimeTraceNDJSONEncoderTests -only-testing:IbudoTests/RuntimeTraceRecorderTests -only-testing:IbudoTests/RuntimeTraceFileWriterTests -only-testing:IbudoTests/RuntimeTraceRedactorTests -only-testing:IbudoTests/DiagnosticsPathResolverTests -only-testing:IbudoTests/PaneLifecycleTraceRecorderTests -only-testing:IbudoTests/AsyncServiceTraceRecorderTests -only-testing:IbudoTests/ExternalOperationTraceRecorderTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTraceTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapRouteTests -only-testing:IbudoTests/ModuleBoundaryDescriptorTests
```

Result: `Early unexpected exit, operation never finished bootstrapping`.

The same early host failure also occurred on one coverage-enabled focused run before any test case output:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-02-final-fixes-local CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/RuntimeTraceRecorderTests -only-testing:IbudoTests/DiagnosticLifecycleRecorderTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTests -only-testing:IbudoTests/RuntimeLaunchBootstrapTraceTests -only-testing:IbudoTests/CommandRoutingLaunchBootstrapTests -only-testing:IbudoTests/ActivityLaunchRecorderTests
```

Result: `Early unexpected exit, operation never finished bootstrapping`.

Lint passed:

```sh
just lint
```

Result: `Done linting! Found 0 violations, 0 serious in 125 files.`

Diff hygiene passed:

```sh
git diff --check
```

Result: no output.

Project file validation passed:

```sh
plutil -lint Ibudo.xcodeproj/project.pbxproj
```

Result: `Ibudo.xcodeproj/project.pbxproj: OK`

## Notes

- Xcode emitted existing project warnings about traditional headermap style during test builds; they did not fail focused verification.
- The full-suite and expanded-suite host failures are unresolved and appear before XCTest reports any individual test case. Focused verification covers the diagnostics, activity, command routing, producer-span, redaction, writer, recorder, and module-boundary changes for this task.
