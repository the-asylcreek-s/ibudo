# Server panel services verification

Branch: `feat/server-panel-services`. Mac implementation only; Linux is a future architecture constraint. Product decisions and task contracts: [implementation plan](../plans/2026-11-12-server-panel-services.md).

## Foundation checkpoint

- Sol plan review: approved after repository inspection. Legacy terminal-only v2 responds `attach first` to unknown unattached operations; the service client must classify it promptly as unsupported without restarting.
- Baseline GUI: actual `~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app` opened. Files panel displayed `/private/tmp`; sidebar restored. This was the existing build, not verification of new code.
- Debug process inspection: helper PID 58961 and app PID 84196. Debug storage namespace `IbudoDebug`, bundle `com.ibudo.app.debug`. Socket list reported one idle live terminal, ID `1CEAA1EB-F48B-4E87-98B1-90B36554FD03`, shell PID 58963. Recheck before any replacement. Production app/helper were left untouched.
- Initial stash `4238035ae3a105f059aced729d133d5f79768466` preserved as an untested reference. No completed implementation milestone yet.

## Integration findings for subsequent tasks

- Files production composition constructs `LocalFileTreeService`, `LocalFilePreviewService`, `LocalFileWatchService`; search rebuild defaults to `LocalFileSearchIndexService`. Existing injected closures let tests keep deterministic inputs. `FileTreeRuntimeStore` also performs direct existence/directory checks that must move with production reads.
- Native image/document preview needs bytes cached locally with a resource lease; opening the original host path would bypass service ownership.
- Remote helper `internal/remotefs` and `internal/remotegit` are in module `ibudo-remote`; a narrow exported module facade can reuse these implementations from the terminal server without copying internals. Any module dependency must also update terminal/helper source fingerprints.
- Git has a repository-bound remote transport and file/conflict operations. Preserve existing native parsing and mutation safeguards; migrate all host I/O, including GitHub and watchers, rather than only replacing the process runner.
- Existing GRDB `AppDatabase.open(at:)` opens a supplied path. `DatabaseBootstrapper` owns migration and recovery, so adding another SQLite process needs coordination before writes; do not copy databases or run competing bootstrap/recovery owners.

## Updated native acceptance authorization

User explicitly confirmed exclusive agent use of IbudoDebug and permits freely opening/closing/restarting it. Use the existing `mini` managed SSH profile for SSH acceptance. Earlier caution about preserving Debug sessions is superseded; production Ibudo and unrelated remote jobs/data remain protected.

## IBD-8 verified

- Sol plan review and implementation review both APPROVE, no material findings.
- `./scripts/build-terminal-server.sh go test -race -count=1 ./...`: passed, 7.030 seconds. `go vet ./...` under the same wrapper: passed.
- `swift test --filter ServerService --disable-code-coverage`: 10 tests passed, covering strict identity/version/request checks, successive cursors, partial frames, timeout/cancellation, oversized response and old-server unsupported reply.
- `swiftlint lint --no-cache --only-rule file_length`: exit 0, 66 warnings and zero serious violations.
- `just build-debug-app`: exit 0, BUILD SUCCEEDED, including project generation with unchanged generated project.
- Actual Debug app quit, Debug helper explicitly replaced using the bundled `--restart` command, then `server.info` succeeded while process inspection confirmed the GUI was absent. Response saved under `.build/server-panel-acceptance/headless-handshake.json`.
- Actual freshly built IbudoDebug relaunched; terminal input `cd /Users/asyl/Documents/ibudo/.build/server-panel-acceptance/files` changed the native tab cwd to the fixture. Existing Files panel still rendered during launch. Panel production paths are intentionally not migrated by foundation.
- Managed SSH baseline before cutover: existing `mini` profile reached Ready, remote cwd `/Users/asyl`, remote Files tree populated. Closed only the created test session through its normal confirmation.
- Logs: `.build/server-service-{go-tests,swift-tests,file-length,debug-build}.log`.

Next: IBD-9 Files, including preview/search/watch and action-routing host checks. Six-panel headless behavior and remote Keychain boundary are not complete yet.

## Files and Ports implementation checkpoint

Foundation is committed at `9d0a9a9e` and IBD-8 is done. IBD-9 Files and IBD-12 Ports are in progress. Files owns production tree/preview/search/watch migration; Ports is independent after foundation. No other tasks are complete.

Ports adds fixed lsof/ps discovery in the Go server and a Swift adapter reusing native parsing. Snapshots identify the host; remote results cannot open/copy viewer-localhost URLs without a configured route. Standalone Ports Go race tests passed. Sol identified freshness being stamped after response and action revalidation checking installation but not epoch; both corrected with focused tests. Full Swift/component/GUI validation is pending the combined build.

Files first compile and Go race tests passed per worker, including contained symlink behavior, >1024 listing, bounded search and FSEvents gap replay. App adapters and component verification are still underway; do not mark IBD-9 complete yet. Existing Go helper fs semantics differ from local Files and are preserved through an explicit local facade.

## IBD-9 Files and IBD-12 Ports verified

- Both final Sol reviews APPROVE after fixing FIFO directory opens, large Quick Look cache leases, canonical/symlink watch invalidation, Ports freshness timestamps and full identity action revalidation.
- Files: 222 component tests passed; final 3 server preview tests passed, including >32 MiB Quick Look. Four Files and four Ports SwiftPM service tests passed. Full terminal-server Go race suite and vet passed; shared filesystem race tests passed. Repository file-length lint exited 0, 66 warnings, zero errors.
- Ports: 10 controller unit tests passed via `just focused-test IbudoUnitTests IbudoUnitTests/PortsPanelControllerTests`. Earlier component selectors selected zero tests and are not evidence. Correct log: `.build/ports-unit-final.log`.
- Fresh `just build-debug-app` passed; log `.build/files-ports-debug-build.log`. Debug GUI quit and its helper explicitly replaced. With GUI absent, service info, list, read, search and ports.scan all succeeded. Responses: `.build/server-panel-acceptance/files-ports-headless.json`.
- Actual fresh IbudoDebug: tree loaded the disposable fixture; hello.txt rendered server text; preview.png rendered its cyan image; search-target found nested/search-target.txt. External text edit refreshed the preview automatically and watch-created.txt appeared automatically.
- Native Ports showed owning hostname asyl-book.local and Python listener 127.0.0.1:58914. Copy reported URL copied; Open launched Zen at that exact URL with body Ibudo Ports acceptance. The Python local-network permission was accepted by the user. Browser test tab closed afterward.
- Pausing only Debug server PID 68119 with SIGSTOP made preview refresh report File unreadable and Ports show Refresh failed / last successful scan. SIGCONT plus refresh restored both. No local fallback observed. PID is a snapshot, not a future restart target.
- Closing the disposable originating terminal retained its existing preview; preview refresh succeeded and Files correctly showed No terminal context.
- Fresh managed SSH mini session reached Ready and populated /Users/asyl remotely. Closed only that test session through its normal confirmation. Production Ibudo remained untouched.
- Scope limits: this verifies the macOS local server bridge; cross-device connection setup remains IBD-5. Managed SSH server-owned lifetime is still IBD-11. Linux implementation remains deferred.

Next: IBD-10 Git, then IBD-11 managed SSH, IBD-13 Snippets and IBD-14 Activity. Parent IBD-4 remains in progress.
