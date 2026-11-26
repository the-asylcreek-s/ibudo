# storage-restore.01 Completion Evidence

Date: 2026-06-03

Implemented `storage-restore.01: SQLite Store And Migration Runner`.

## Scope Completed

- Added the `IbudoStorage` target.
- Added GRDB through SwiftPM.
- Added production and test database path resolution.
- Added numbered migration tracking and the initial SQLite schema.
- Added database bootstrap, summary reporting, and corrupt database move-aside recovery.
- Added app-launch storage bootstrap and lifecycle log events.

## Verification

Focused storage tests passed:

```sh
xcodebuild test -quiet -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-recovery-green-structured CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/DatabaseRecoveryTests
```

App target build passed after rerunning with normal Xcode cache access:

```sh
xcodebuild build -quiet -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-launch-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Full test suite passed after rerunning with normal Xcode runtime/cache access:

```sh
xcodebuild test -quiet -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-storage-restore-01-full-tests-escalated CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

The sandboxed full-suite run failed before test-bundle connection with:

```text
Test crashed with signal kill before establishing connection.
```

The elevated rerun passed all listed tests.

Runtime launch command:

```sh
open -n /tmp/ibudo-storage-restore-01-launch-build/Build/Products/Debug/Ibudo.app
```

Recent macOS logs showed `Ibudo[59719]` checked in, signaled ready, and terminated cleanly after launch.

## Runtime Database Evidence

The production database verified here is now named:

```text
~/Library/Application Support/Ibudo/server.sqlite
```

SQLite verification:

```text
schema_version: 1
table_count: 15
```

Tables:

```text
activity_events
command_usage
file_tree_index
git_repo_cache
github_cache
notification_records
recent_locations
schema_migrations
search_records
session_layout_snapshots
session_pane_tabs
session_windows
session_workspace_tabs
snippets
storage_recovery_events
```
