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
