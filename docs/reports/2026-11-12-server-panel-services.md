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

## IBD-10 implementation design checkpoint

Sol inspected owning code and approved reusing the Go helper through a narrow exported gitrepository facade. GitOperationQueue will retain Swift workflow policy while a server-owned repository lease spans its complete closure. Commands receive accepted in-memory IDs/status; lost responses query status, never blindly execute again. Chunked transfer preserves Git bounds without expanding all service envelopes. Server binds repositories and receipts to installation/epoch. Host GitHub environment must use a fresh macOS session baseline per workflow, not the long-lived process inherited environment.

Worker /root/git_implementation owns Git/GitHub/server/client/test code. Go phase then Swift integration; root owns GUI acceptance and final review. IBD-10 is in progress, not verified. Root created disposable fixture `.build/server-panel-acceptance/git` with one committed tracked file, a modified line and an untracked file, using repository-local test author config only. No Git implementation completion claim yet.

IBD-9/12 commit: a66759dc. Memory verified UUID 8e96b3d5-5f70-4580-9e2d-ab6d04e6ac72; Kaneo IBD-9 and IBD-12 marked done and read back. Disposable Python listener PID86981 was verified by its exact command and stopped after acceptance; its fixture script remains available for reruns.

## IBD-10 native checkpoint, still in progress

- Fresh Git build passed initial headless discovery/status/diff/stage/unstage, recorded in `.build/server-panel-acceptance/git-headless.json`. Native stage/unstage, branch creation and stash creation passed.
- Native apply-stash preflight failed with `lease_lost`, reported as unknown outcome; direct fixture inspection confirmed no tracked worktree change. Worker reproduced the classifier rejecting `hash-object --no-filters -- <paths>` without a mutation lease. Narrow read-only allowance implemented with regression proving `hash-object -w` still requires the lease. Full Go race passed 8.909s; fresh Sol review APPROVE. Native retest awaits rebuilt Debug server.
- User supplied `/Users/asyl/Documents/test-prs` with ignored `.env.auth` for PR workflow checks. No credential contents displayed. Actual IbudoDebug refresh showed four open PRs. Native PR #12 Checkout completed, branch became `p3`, and direct Git status confirmed clean worktree tracking `origin/p3`. No GitHub PR was created, closed or merged.
- User requires formatting all touched code, especially Go. Worker reports 81 Swift files formatter-idempotent and 23 Go files gofmt-clean; manifest `.build/server-panel-formatted-files.txt`. Formatting exposed file-length limits, addressed by cohesive test/model splits; focused Xcode revalidation remains running.
- Git remains in progress. Stash retry, conflict acceptance, managed SSH Git acceptance and final build/verification remain before completion.

### IBD-10 follow-up acceptance

- Fresh final Debug build passed. Debug GUI quit and only Debug server explicitly restarted with bundled helper. Native Apply Stash now succeeds; tracked.txt changed exactly to Changed second line and the stash remains.
- Native conflict Use both failed with unsupported file metadata. Worker reproduces against disposable copy via live server; root fixture remains UU. Metadata-rejection branch investigation pending, no cause yet confirmed.
- User-authorized test-prs copied to previously absent /Users/asyl/Documents/test-prs on mini, including ignored auth file with mode600. Native managed mini reached Ready; remote repository/history, disposable file diff/stage/unstage passed, with direct remote index verification. Test session closed normally. Remote PR actions remain disabled with remote-unavailable message despite active Git. Investigation pending. Local test-prs restored to main with clean worktree after PR12 checkout check.

### Confirmed Git acceptance fixes

Conflict metadata rejection traced to system-added com.apple.macl, matching an allowance already present in Swift. Narrow Go policy parity preserves rejection of missing/changed/unexpected attrs and added ACL. Full helper race suite passed; server race passed8.696s; all bundled helper artifacts synced/fresh. Fresh Debug native Use both, Stage resolved and Commit PASSED. Index contains Main line then Side line, no unmerged entries; fixture commit942ddb4 and clean worktree.

Remote PR readiness failure confirmed via file probes and runtime falsification: transport bind/capability/channel/currentness all pass, but GitHub capture awaited full coalescer drain. SSH acquisitions6.5–7.1s versus polling~5.08s leave queue permanently nonempty. Switching Git panel to Files and waiting18s produced readiness schedule/provider/available; returning to Git enabled Refresh PR. Worker adding blocked-refresh regression and moving context capture after resolution but before refresh drain. Temporary probes in three Swift files must be removed before completion.

Current verification: final conflict policy Sol APPROVE, helper race10.666s/server race8.696s. Current bundled server with GUI absent passed fresh discovery/status/diff/stage/unstage and restored index. just terminal-server-lint passed; go vet of affected helper remotegit/remotegithub/gitrepository passed. Full remote-helper-lint fails unchanged internal/remotetool/actions.go:106 unreachable return, confirmed present in HEAD; left out of scope.

Readiness final approach uses store didUpdateResolvedContext at completed retarget and accepted coordinated snapshot publication, weak runtime capture. Sol APPROVE. Extended regression confirms readiness before first blocked acquisition completes and branch/HEAD update after its publication while second acquisition remains blocked. Broader component fixtures adjusted to explicit local resolver/bundle and correct test synchronization; final rerun pending. No timer/coalescer behavior changes.

### Remaining remote PR acceptance boundary

Clean readiness build: fresh native mini session enables PR Refresh directly, no Files-switch workaround. Request still fails. Complete probes prove optional remote.<name>.gh-resolved absence accepted, valid UTF8/empty output, preferred origin selected, then HTTP status0/failure timeout/outcome uncertain.

Direct mini repository-scoped gh REST and equivalent GraphQL metadata query both succeed after direnv fixture approval. Worker drove exact deployed ibudo-remote independently of GUI: handshake/discovery pass, github.begin~0.75s, fresh GraphQL and REST each time out~15.38s without response. Thus this remaining failure is helper process network path, not GUI queue or environment startup. Little Snitch is running on mini; system proxy unset. No firewall cause yet proven. Read-only traffic export requires administrator and sudo-n unavailable. User async question about pending/blocked ibudo-remote -> api.github.com connection sent; no network rules changed. Worker checking DNS, then removing temporary probes. Git completion remains pending native remote PR read/checkout acceptance.

Follow-up comparison confirms helper TCP443 stays ESTABLISHED during a15.003s timeout, while gh succeeds0.911s at the same peer. Standard proxy variables absent. TLS/HTTP or process filtering remains unresolved. Evidence `.build/server-mini-helper-network-comparison.log`.

## IBD-11 shared storage prerequisite

Swift bootstrap/recovery now takes a stable sibling exclusive lock and publishes generation-bound readiness. Go takes a shared lock across validation, opening the existing schema12 database, the operation, and closing. Persisted binding permits restart without GUI bootstrap; missing or mismatched storage is rejected.

Worker reports Go race prerequisite tests passed1.554s, including interoperability with a real Swift-created database, retained invalid profiles and ordered identities, binding reload, no-create, schema rejection, locking/cancellation and explicit managed attach rejection. Swift bootstrap/export and LocalServerTerminalSession tests passed. Storage Sol specification and quality reviews approved. Production managed SSH has not switched yet.

SQLite module fetched directly and verified against the official sum.golang.org module/mod checksums retrieved through mini. Checksum verification was not disabled. Evidence `.build/ssh-sqlite-official-checksum.txt` and `.build/ssh-go-prerequisites.log`. All30 changed Go files were gofmt-clean at this checkpoint.


## IBD-11 reviewed prerequisite checkpoint

Shared database access, canonical Go profile reads/CRUD, native-compatible argv and recovery fingerprints, typed profile services, and explicit managed attachment are implemented. Production SSH still uses its existing path. Recovery/import, bounded payload transfers, persistent connection/helper/transfer ownership, protected local insertion and native composition remain unfinished.

Final Sol specification and quality reviews approved the scoped prerequisite. Fixes preserve native Unicode/UUID handling, credential normalization, malformed-record diagnostic order, distinct single/list overflow behavior, concurrent owner pinning and pre-read invalidation cursors. Native fixtures contain471 list results including465 malformed combinations, plus470 single-record reads; Go matches both. A deterministic cursor regression confirms that a concurrent commit cannot be acknowledged by an older snapshot.

Verification:
- Full Go race suite passed9.735s; final cursor-specific race regression passed1.984s.
- Swift selected suites passed10 tests: terminal1, storage5, service4. Swift also read back the Go-written profile mutation.
- All21Go and11Swift files in the34-file prerequisite manifest are formatter-idempotent. Repository file_length passed across1620 files with67 warnings and no errors; diff check passed.
- Fresh IbudoDebug build and deep strict signature verification passed. Only the Debug helper was restarted. Native app startup, restored clean Git fixture, new terminal input/output marker and closing that temporary tab passed. App quit confirmed, production Ibudo untouched.

Evidence: `.build/ssh-checkpoint-go.log`, `ssh-cursor-race.log`, `ssh-checkpoint-swift.log`, `ssh-checkpoint-interop-verify.log`, `ssh-checkpoint-file-length.log`, `ssh-checkpoint-debug-build.log`. Manifest `.build/ssh-prerequisite-manifest.json` records exact scope. Whole `go mod verify` reports missing ziphash for the existing local ibudo-remote replacement; fetched SQLite/uniseg releases matched official checksums, verification was never disabled.


## IBD-11 connection owner checkpoint

Go now owns the SSH master and ordinary interactive PTY. Connect snapshots the exact stored profile revision, uses the owner's environment, and publishes a connection/generation/terminal resource through the existing retained operation receipt. Viewer detach leaves the process alive; explicit exact-generation disconnect ends it. The terminal ledger retains managed identity so a replacement server cannot recreate a local shell for that ID.

Full Go race suite passed in 18.459s, focused lifecycle tests in 1.992s, and server vet passed. Root independently checked all nine manifest hashes and `gofmt` output; `git diff --check` passed. Sol specification and quality reviews approved. Exited-terminal replay retention is intentional; exact-generation pane-close finalization remains a required native lifecycle integration step.

Actual mini acceptance used a separate current helper and a private SQLite backup of Debug profiles, with IbudoDebug absent. Lost submit was resolved, repeated submit returned the same resource, two viewers detached, a later viewer reattached to the same PID, and the remote shell answered another command. Stale generation was rejected and explicit disconnect completed. The fixture helper exited. Production and Debug services were untouched. Evidence `.build/ssh-connection-real-mini.log`, `.build/ssh-connection-{go-full,focused,vet}.log`, `.build/ssh-connection-manifest.json`. A first direct `go build` lacked the required libghostty include flags; the documented `scripts/build-terminal-server.sh go build` succeeded.

This checkpoint does not switch native SSH. Helper/CWD/transfer ownership, protected local insertion and native composition remain next, followed by actual GUI quit/reopen acceptance.

## IBD-11 helper, CWD and filesystem checkpoint

Go now owns the existing helper catalog, verified installation, authenticated primary/filesystem transports and private CWD reporting channel. Eight embedded shell assets match the decoded native scripts. The terminal-server fingerprint includes these assets. `ssh.files.request` uses the retained exchange, and exact-generation `ssh.close` finalizes runtime terminal storage while preserving managed tombstones. Ordinary disconnect retains exited replay.

Full server race suite passed in 17.477s and the remote-helper module race suite passed all packages. Specification review found that required transport loss retained advertised capabilities. The focused regression reproduced this, then passed after the minimal fix cleared capabilities alongside CWD while leaving SSH connected. Final focused race suite passed in 2.069s. Root verified all 25 manifest hashes,16 Go files gofmt-clean, nine shell syntax checks and diff-check. No Swift sources changed.

Fresh Debug build v3 and deep strict signature verification passed. Root replaced only the Debug helper and opened the actual native GUI. Existing five profiles remained visible; a new native terminal printed IBUDO_HELPER_BUILD_OK and exited normally. A service-created mini resource using default bundled helper assets remained alive across actual GUI quit. The same terminal PID and helper session continued reporting CWD, serving filesystem requests and accepting shell input. Disconnect, final close, repeated close, and refusal of both managed and generic reattachment passed. Debug ended closed, its helper remains running; production Ibudo was untouched.

Evidence: `.build/ssh-helper-packaged-acceptance-v3.log`, `.build/ssh-helper-debug-build-v3.log`, `.build/ssh-helper-{server-final,remote-final,capability-red,capability-green}.log` and `.build/ssh-helper-manifest.json`. The first packaged probe reached successful GUI-independent operation but expected the wrong denial event type at final close; the corrected v2 probe passed. The earlier independent mini probe also passed at `.build/ssh-helper-real-mini.log`.

This is packaged server and helper acceptance. Production native managed SSH actions still use the old implementation. Git/upload/tool integration, native adapters and protected insertion remain required before IBD-11 completion.

Quality review also found that an oversized encoded frame could consume a pending request slot before any bytes were written. A live filesystem-helper regression reproduced exhaustion after 33 rejected 800 KiB requests. Frame validation now precedes pending/history registration, and the complete sshclient race suite passed in 3.446s. Both Sol reviews approve the final 25-file manifest. Packaged acceptance v3 passed against that exact source after rebuild and signature verification. Evidence `.build/ssh-helper-oversize-{red,green}.log`.


## IBD-10 final remote PR acceptance, 2026-11-12

After the user reported mini network permissions ready, unchanged packaged Debug build b76c4f5c passed native PR refresh and checkout. Four open PRs loaded. PR12 Checkout reached clean p3 at 3323836edf3476eda94be9c74d5ca137768e03c8; native branch selection restored clean main at f40f07d543ffcb3b386dd5d813cef419b0a0d9c9. Test SSH pane closed and Debug quit. No PR changed remotely, no token values logged and no application/network changes for this retry. The specific Little Snitch rule was not inspected.

Evidence `.build/git-mini-pr-acceptance.json`, `.build/git-mini-pr-restored.log` and actual CUA/remote Git observations in this thread at 07:12–07:19 UTC. IBD-10 is now complete. IBD-11 managed SSH remains active; Snippets and Activity remain pending.


## Managed SSH Git and transfer checkpoint

The persistent owner now runs lazy Git transports and retained Git jobs, bounded upload chunks/commit receipts, remote copies, and existing tool installation. Copy rejects same-file replacement across profile aliases and ports. Strict4096request budgets trigger transport replacement before dispatch, draining accepted requests without replay. Final acknowledged replies remain readable after retirement.

Sol specification and final quality rechecks approved all26manifest files. Regressions reproduced and fixed alias replacement and retirement reply loss. Real bundled-helper boundary tests cross4096requests during copy and concurrent Git commit, verifying one commit/hook and source revision checks. Full server/helper race suites passed; final client race3.559s and targeted server copy/Git race10.867s passed after the reply fix. Server/sshclient vet, all26hashes, gofmt and diffcheck passed. Full helper vet retains unrelated existing actions.go106 failure.

Actual-mini v3 with GUI absent and zero viewers passed Git discovery/stage/unstage, lost/duplicate operation receipts,230400-byte upload/duplicate chunks/lost commit acknowledgement, copy digest and stale session rejection. Own test fixtures/process cleaned. The subsequent tiny reply-race correction has red/green tests; exact reviewed26files built independently from HEAD plus the manifest as v4, excluding ongoing native work. Build SHA2561887b3821348086492b0ee49a2b0688ef6dd0c6de10bd63b0ed9446d52b60a0c, log `.build/ssh-transfer-probe-v4/build.log`. Scratch source snapshot removed.

A257MiB mini baseline was stopped by300s harness timeout at23724032bytes, before the budget boundary; it is not counted as a successful large-transfer test or budget reproduction. Local real-limit tests supply that coverage. Evidence `.build/ssh-rollover-*.log`, `.build/ssh-retirement-*.log`, `.build/ssh-git-transfer-real-mini-v3.log`. Native production cutover and full tool bridge remain incomplete and outside this checkpoint.
