# activity-diagnostics.01 Completion Evidence

Date: 2026-06-05

Implemented `activity-diagnostics.01: Activity Event Store`.

## Scope Completed

- Added typed activity event contracts in `IbudoCore`.
- Added migration `003_activity_events_schema`.
- Preserved legacy placeholder `activity_events` rows during migration.
- Added `ActivityEventStore` append, batch append, recent query, count, and prune APIs.
- Added redaction and truncation before persistence, including authorization redaction in summary, message, and metadata strings.
- Added tolerant legacy decoding for non-fractional ISO8601 timestamps and invalid/non-object legacy metadata payloads.
- Added activity recording for existing config/keymap diagnostics, storage recovery, and command dispatch failed/unavailable/confirmation-blocked results.
- Kept Activity Log UI, diagnostics export, runtime trace files, notifications, Git runtime, SSH runtime, and terminal runtime out of scope.

## Verification

Focused review-fix tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-review-fixes-main CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventRedactorTests -only-testing:IbudoTests/ActivityEventMigrationTests -only-testing:IbudoTests/ActivityEventStoreTests
```

Focused activity and boundary tests passed:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-focused-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ActivityEventContractTests -only-testing:IbudoTests/ActivityEventMigrationTests -only-testing:IbudoTests/ActivityEventRedactorTests -only-testing:IbudoTests/ActivityEventStoreTests -only-testing:IbudoTests/ActivityLaunchRecorderTests -only-testing:IbudoTests/DatabaseSummaryStoreTests -only-testing:IbudoTests/CommandBoundaryTests
```

Full test suite passed outside the sandbox after a sandboxed run failed before XCTest connected with `IDELaunchServicesLauncher`:

```sh
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-full-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Build passed outside the sandbox after a sandboxed run failed before compilation because SwiftPM could not write to `~/Library/Caches`:

```sh
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-activity-01-build-final CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Lint passed:

```sh
just lint
```

Diff hygiene passed:

```sh
git diff --check
```

## Residual Risk

- Count-based retention currently prunes on every append and can do heavy work near the default 10,000-event cap. This is a performance follow-up, not a correctness blocker for this task.
