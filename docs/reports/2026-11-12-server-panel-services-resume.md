# Server-panel implementation resume

## Current override, 2026-11-12 07:24 UTC

IBD-10 Git acceptance is now complete. Native mini PR refresh loaded PRs 12, 10, 9 and 8, and PR12 checkout reached clean p3 at 3323836edf3476eda94be9c74d5ca137768e03c8. Native branch selection restored clean main at f40f07d543ffcb3b386dd5d813cef419b0a0d9c9. Test SSH pane closed and Debug quit. Evidence `.build/git-mini-pr-acceptance.json` and `.build/git-mini-pr-restored.log`, recovered from the actual 07:12–07:19 CUA/SSH tool results. User reported mini permissions ready; specific Little Snitch rule was not inspected. No code/network changes needed for retry. Earlier network-blocked entries below are historical.

New user instruction: all newly spawned subagents/delegates use `service_tier: default`, standard speed. This overrides earlier AGENTS instruction to omit service tier. T3 delegate API advertises `target.options.serviceTier: "default"`; use that explicit option. Current collaboration spawn API has no tier control, so do not use it for new agents.

Active worker `/root/ssh_implementation` owns uncommitted Go Git/upload/copy/tool work and then native integration. Root owns durable tracking, acceptance, reviews and commits. Latest completed checkpoint b76c4f5c. No root build active. Snippets and Activity remain pending.

2026-11-12. /Users/asyl/Documents/ibudo, branch feat/server-panel-services. User authorized all IBD-4 work, Sol loop, real IbudoDebug GUI acceptance, sensible decisions, commits, no worktree. Format all touched code, especially gofmt. Root owns docs/memory/Kaneo/GUI/fixtures/commits. Preserve production Ibudo and unrelated data. User exclusively permits Debug app/helper open/close/restart. Managed SSH test profile mini.

## Contract and durable plans

Persistent Go owner must run with host GUI closed. No server-driven Swift companion. Linux implementation deferred; design portable ownership now. Keychain assistance only direct owner GUI, never remote viewer export/insertion/management. Preserve existing databases/history/IDs in place and GUI layout writer.

Main plan docs/plans/2026-11-12-server-panel-services.md. Sol implementation plans beside it for managed-ssh, snippets and activity. Report docs/reports/2026-11-12-server-panel-services.md records evidence.

## Completed and checkpointed

- Foundation IBD-8 done, commit9d0a9a9e.
- Files IBD-9 and Ports IBD-12 done, commita66759dc. Full service/component/GUI/headless acceptance recorded. Memory UUID8e96b3d5-5f70-4580-9e2d-ab6d04e6ac72. Kaneo read back done.
- Git IBD-10 implementation checkpoint commit0d3b8780, NOT marked done due remote PR network acceptance below. Sol Go and Swift final APPROVE.

Git code owns discovery/commands/repo files/watch/GitHub host environment through server, workflow-wide mutation leases, bounded in-memory receipts/status/no replay. Canonical server roots avoid viewer I/O while injected local tests retain symlink semantics.

Git tests: server/helper full Go race pass (latest8.696s/10.666s),186 final Git context+GitHub components (139+47) pass, earlier115 formatting components pass. Formatting115files89Swift26Go idempotent, repo file_length exit0, diff-check clean. Manifest .build/server-panel-formatted-files.txt. Terminal-server vet and affected helper package vet pass. Full helper vet fails unchanged remotetool/actions.go:106 unreachable return, present in HEAD; do not expand scope. Earlier broad GitChangesDiffService raw two.txt pathspec expectation also preexisting HEAD mismatch.

Native local Git status/diff/stage/unstage/branch/stash creation pass. Apply-stash preflight lease_lost fixed by narrow read-only hash-object --no-filters -- paths allowance (write variant still leased), native retry passed. Conflict Use both failed because Go exact xattrs rejected system-added com.apple.macl; aligned existing Swift allowance, rejected other changed/missing/unexpected attrs/ACL, native resolve/stage/commit now passes. Disposable conflict commit942ddb4, clean.

Readiness starvation fixed: SSH polling~5s vs acquisitions6.5–7.1s meant global coalescer drain never ended, blocking GitHub capture. Store callback at resolution+accepted snapshot publication now captures readiness and branch/HEAD independent of drain; regression blocks successive acquisitions proving both. Fresh native mini PR Refresh enabled directly, no Files-switch workaround.

Local test-prs PR refresh4PRs +PR12 checkout to p3 passed, main restored clean. Mini managed Ready/history/diff/stage/unstage passed; disposable remote acceptance file removed. Current server headless discovery/status/diff/stage/unstage passed GUI absent, index restored.

## Open Git acceptance: helper outbound network

User supplied ~/Documents/test-prs with ignored .env.auth GH_TOKEN, explicitly authorized copy same path mini. Copy made into previously absent /Users/asyl/Documents/test-prs on mini, .env.auth mode600. Exact .envrc dotenv .env.auth approved with direnv allow; token presence checked boolean only. NEVER print/store credentials.

Direct mini repo-scoped gh REST and equivalent GraphQL metadata both succeed. Native remote PR Refresh reports repository-unresolved. Complete temporary probes proved discovery succeeds, then HTTP status0/failuretimeout/outcomeuncertain. Worker exact deployed helper independent of GUI: discovery~0.44s, begin~0.75s, fresh REST+GraphQL each timeout~15.38s. Therefore not GUI scheduling or environment startup. Source-ID invalidation hypothesis excluded. DNS debug says native cgo hostLookupOrder, NOT proof DNS completed.

Little Snitch running on mini, no system proxy. Firewall cause NOT proven. Scoped unified log empty; sudo-n traffic export failed password required. No firewall/network changes. Async user question pending: whether mini shows pending/blocked ibudo-remote -> api.github.com. Continue independent work; do not claim Git done until native remote PR list/checkout accepted or user changes scope.

Evidence .build/server-mini-github-headless.log, server-mini-github-dns.log, server-mini-helper-dns.log, server-github-command-probe.log. Scripts in .build/server-panel-acceptance. All temporary probes removed from source, three service files byte-identical to preprobe hashes. Clean final build .build/server-git-checkpoint-build.log PASS. Debug GUI now CLOSED, last test mini session closed normally. Source clean aside from root plan/resume docs when written.

Latest network comparison: helper retained ESTABLISHED TCP443 during15.003s timeout; gh REST succeeded0.911s against the same peer, standard proxy variables absent. DNS/TCP/different-peer explanations excluded for that reproduction; TLS/HTTP or process filtering remains. Evidence .build/server-mini-helper-network-comparison.log. Bounded process-only TLS/HTTP2 variants each still timed out15s. Native sample exposed only runtime waits, no useful TLS/trust/HTTP frames. Diagnosis stopped; all probe processes exited, no source/binary/network changes. Evidence .build/server-mini-helper-tls-variants.log and server-mini-helper-stack-sample.log.

## Active implementation

/root/ssh_implementation owns IBD-11 full Go/Swift/storage/terminal/helper integration and tests. Fresh agent received full contract and Sol plan. No other implementation worker active. Do not edit owned files or run competing shared DerivedData builds; coordinate. Root has no active build. SSH Kaneo now in-progress.

SSH prerequisites: shared sibling advisory DB lock (Swift exclusive bootstrap/migration/recovery, Go shared operation open-close), persisted validated schema12 readiness binding, no Go migration/recovery/CREATE; explicit managed attach NEVER generic get/create local shell. Go owns master/PTY/helper/CWD/transfers; owner keys/agent/env; viewer detach doesn't destroy connection; explicit disconnect does. Direct local credential capability must not trust claimed isLocal/UID through future forwarding. Native protected Keychain policy retained. Root GUI quit/reopen same mini connection required.

Storage/managed-attach prerequisites now implemented but production SSH remains unswitched. Go race prerequisite suite passed1.554s with real Swift-created schema12 fixture, invalid profile/ordered identity preservation, binding reload, no-create, schema rejection, EX/SH exclusion/cancellation, missing/stale managed attach rejection. Log .build/ssh-go-prerequisites.log. Swift bootstrap/export and LocalServerTerminalSession tests passed per worker. Storage Sol specification and quality reviews APPROVE. Profile codec/recovery/import and connection ownership are next.

SQLite dependency resolved: local Google checksum/proxy endpoints timed out, but mini curl fetched official sum.golang.org signed lookup. Exact module/mod hashes added to TerminalServer/go.sum; GOPROXY=direct go mod download then succeeded against both expected hashes, GOSUMDB never disabled. Evidence .build/ssh-sqlite-official-checksum.txt. No fetch/build active under root. Worker owns Go tests. At checkpoint all30 changed Go files were gofmt-clean; recheck final changes.

Snippets/Activity pending. Sol read-only plans saved and Kaneo guidance updated. Snippets existing schema/IDs/exact body/order, async native actions, large-content pagination/chunks. Activity no schema migration, reserved metadata producer attribution, bounded active-sidebar history polling, mutable rows merged byID, server host facts/client diagnostics separate.

## Tracking

Workspace vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x; project wea193uincvl4g1r1d2al2h1; parent ljga3rz9tbu8hrp6n1ac98xe remains in-progress.
Git s7p2x9ftkqgn6t49szpo3515 in-progress. SSH yidca8hlvbjlk6fi37rdkm29 in-progress. Snippets kcdra327cizpc6o3rqmgwkmt to-do. Activity dmy88yhhhkrj64udg8mllumo to-do.
Basic Memory knowledge note projects/ibudo/Ibudo Git server bridge - IBD-10 acceptance checkpoint.md UUIDd3ed2c76-838e-41f9-9055-487f067c9a0b. Read current checksum before updates. Jotty https://jotty.asylcreek.xyz/note/d3ed2c76-838e-41f9-9055-487f067c9a0b. Follow remember+Kaneo skills readback.

## Runtime/tools

App ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app. Socket ~/Library/Application Support/IbudoDebug/server/server.sock. Bundled helper app/Contents/Helpers/IbudoTerminalServer.app/Contents/MacOS/terminal-server --socket ... --state-dir ... --restart. Recheck PIDs; production untouched. Shared DerivedData from justfile, coverageNO, serial.
CUA initialized binding app; after compaction rewriteDocumentation. Latest completion summary Closed diagnostic client; app isRunning false observed. Local fixtures .build/server-panel-acceptance/git (changed tracked file+untracked, retained stash), git-conflict(clean resolved commit), files. Python listener from earlier Ports stopped; script remains.
Use tools ALL_TOOLS discovery with narrow names/descriptions. BasicMemory bm_search/read/write/edit projectknowledge. User authorization persists; no permission needed for implementation, restarts or commits. Only unresolved optional user question is mini network filter status.

Latest prerequisite checks: full Go race suite passed10.296s (.build/ssh-go-all.log); Swift read back Go-written profile mutation (.build/ssh-storage-interop-verify.log). Uniseg0.4.7 dependency also verified against official module/mod checksums fetched through mini, no verification disabled. Worker owns profile/argv implementation. OpenSSH compatibility map appended to SSH plan. IBD-11 Basic Memory UUIDa7ba88b2-103d-4b40-8438-e3e33890e866.


## Latest reviewed prerequisite checkpoint

All34 source/test/dependency files in `.build/ssh-prerequisite-manifest.json` reviewed and verified. Storage/profile/argv/fingerprint, typed API/native adapter and managed attachment prerequisites are dormant with no production SSH cutover. Sol spec+quality APPROVE after all findings fixed, including native single/list overflow behavior and API owner/cursor races. Native v5 fixture471 list results (465 malformed combinations) plus470 single-read results match Go. Full Go race9.735s plus final cursor regression1.984s; selected Swift10 tests and Swift re-read of Go mutation pass. All21Go/11Swift files formatter-idempotent; file_length1620files exit0/67warnings/0errors. Fresh Debug build and signature verify pass. Debug helper restarted to new build, native startup/new terminal printed IBUDO_SSH_PREREQUISITE_OK, temporary tab closed, app quit confirmed. Production untouched. Committed9b9e8baf. Server vet also passed. No root tests/builds running.

Worker `/root/ssh_implementation` released after commit, continues remaining IBD-11 work. `.build/ssh-worker-checkpoint.md` holds detailed commands and ownership. Next full task work: recovery/import, bounded profile snapshot/draft transfers (16MiB native draft exceeds64KiB service envelope), persistent connection/master/PTY/helper/CWD/transfers, local protected insertion with real direct-peer trust, native composition. No task completion claim. Root owns GUI/memory/Kaneo/commits. Basic Memory IBD-11 UUIDa7ba88b2-103d-4b40-8438-e3e33890e866. `go mod verify` hits existing local replacement ibudo-remote missing ziphash; do not expand scope or disable verification.

Post-9b9e8baf: worker implements recovery endpoints/contracts and bounded profile transfers. Recovery candidate goldens initially470 rows passed; Sol spec found malformed UTF8 TEXT child decoding difference (GRDB repairs, Go rejected), confirmed by expanded native v2 matrix600 addressable rows. Worker fixes stored-row/child decode using existing x/text while keeping native scalar recovery strict, adds malformed UTF8 shapes. Recovery spec not approved yet; code uncommitted. Helper ownership/protocol/install/transfer map appended to SSH plan by read-only Sol review, delivered to worker. Root no tests/builds active; GUI remains closed.


## Recovery and exchange verified checkpoint

Recovery and bounded profile exchange implemented; production SSH remains unswitched. Both Sol specification reviews and combined 20-file quality review APPROVE. Manifest `.build/ssh-recovery-exchange-manifest.json` matches all source hashes. Native fixture v4 has 680 list and 679 individual/recovery rows, including malformed UTF8 and native-valid launch-unsafe addresses. Full Go race suite passed 12.711s; eight Swift service/exchange tests passed. `just generate` passed; repository file_length 1624 files, 67 warnings, zero errors. Root independently checked all 12 Go and eight Swift files formatter-idempotent and diff check clean.

Real socket probe `.build/server-panel-acceptance/ssh_exchange_socket_probe.py` ran against a separate server/fixture with GUI absent. `.build/ssh-exchange-real-socket.log` confirms 680 native golden rows, immutable snapshot, lost submit resolved, repeated submit no duplicate mutation, native recovery match, fixture profile deletion and released receipts unavailable. No production storage used. This is service acceptance, not GUI composition acceptance.

Next worker stage: owner-side OpenSSH import, then trusted local peer/binding adapter, complete persistent connections/PTY/helpers/CWD/transfers and native routing. Final mini quit/reopen same-connection acceptance remains required. IBD-11 stays in-progress. Root owns GUI/memory/Kaneo/commits; no root test/build active.


## Latest remote PR diagnostic

Fresh native IbudoDebug mini connect reached Ready, authenticated CWD selected `~/Documents/test-prs`, Git repository clean/main discovered. PR Refresh still returned repository-unresolved; action trace at 2026-11-12T05:22:06Z reports github_refresh_failed after 18.263s. Test SSH session exited; Debug quit confirmed through app inventory, production still running.

A disposable remote helper SIGQUIT stack probe now isolates the wait to `net.(*netFD).connect` / `internal/poll.(*FD).WaitWrite`, before TLS, while HTTP transport waits for a connection. Only function names retained; no raw stacks/credentials saved. Evidence `.build/server-mini-helper-go-stack-v3.log`, probe `.build/server-panel-acceptance/mini_github_go_stack.py`. This narrows the earlier ambiguous TCP ESTABLISHED observation: OS socket state did not prove Go connect completed. Process filtering is still a hypothesis, not a confirmed cause. No network rules/source/binaries changed. Probe exited; one earlier diagnostic SSH child9574 was explicitly terminated after stderr pipe backpressure, corrected with concurrent drain. User async question asks whether Little Snitch on mini shows blocked/pending helper traffic. Continue SSH work without waiting.


## OpenSSH importer verified checkpoint

Go importer and native typed adapter now preserve native Includes, source identity, syntax/risks/provenance, resource limits and stable preview IDs. Sol found and fixed candidate-validation phase ordering before ordinal consumption. 44 native golden previews pass. Confirmation uses immutable retained owner preview plus selected IDs/risk acknowledgements; atomic preview claim allows only one confirmation and redirects subsequent requests to original operation receipt, without replay even after its result expires. Production native profile UI is still unswitched.

Sol spec and quality APPROVE; exact 12-file manifest `.build/ssh-import-manifest.json` matched by root. Full Go race12.597s `.build/ssh-import-go-final.log`, 10 Swift tests/3suites `.build/ssh-import-once-swift-v2.log`; file_length1627 files/67warnings/0errors; generate passed. Root checked all8Go/4Swift files formatter-idempotent and diff clean. Independent real socket test `.build/ssh-import-real-socket.log` confirms GUI absent, retained source after file replacement, risk acknowledgement, lost submit resolution, duplicate-confirmation prevention, fresh IDs/shared timestamp/native provenance and fixture-row cleanup. First test script used wrong JSON key provenance, corrected to sourceProvenance; this was a probe error, no application fix.

Fresh Debug build `.build/ssh-import-debug-build.log` PASS; deep strict signature verify PASS. Only Debug helper replaced, installation identity preserved. Actual GUI startup restored clean Git fixture; new terminal printed IBUDO_SSH_IMPORT_OK. Terminal exited normally; empty Tab7 remains, Debug app quit confirmed. Production untouched. No root build/test active.

Next: direct-local peer/binding and descriptor inheritance protection, persistent connection/master/PTY/helpers/CWD/transfers, async native routing and final mini GUI quit/reopen same-connection acceptance. Read-only peer review decisions added to managed SSH plan; no Mach/XPC architecture needed under scoped ordinary-forwarder boundary. User's mini Little Snitch question remains pending.


## Trusted peer and storage binding verified checkpoint

Post-request LOCAL_PEERTOKEN/SecCode authorization checks the actual signed containing GUI code and canonical executable path. Ordinary socket clients and claimed JSON locality cannot bind storage. Native bootstrap publishes readiness under existing exclusive lease and binds asynchronously; failed initialization can retry idempotently. Both native socket factories set CLOEXEC under the lock covering the single forkpty site, preventing inheritance before exec. Existing SSHCredentialProductionCompositionInstallation type moved cohesively to its owning composition file to keep formatted IbudoApp within file_length. No profile UI/process ownership cutover or protected insertion yet.

Sol SPEC and QUALITY APPROVE. Exact18-file manifest `.build/ssh-peer-manifest.json`; root verified every hash and7Go/11Swift formatter-idempotence. Full Go race18.152s `.build/ssh-peer-go-final.log`; signed-owner/copy-path/actual-forwarder tests passed; actual native service/viewer socket fork+exec inheritance test passed both cases `.build/ssh-peer-inheritance-swift.log`. Focused5transport/3PTY/2readiness tests passed. file_length1630files/67warnings/0errors and diff-check clean. Debug buildv2 PASS after missing imports corrected for relocated type, no production source changes afterward.

Root runtime evidence `.build/ssh-peer-native-acceptance.json`: actual signed GUI created previously absent binding to existing Debug DB; all5existing profileIDs match SQLite; ordinary unsigned socket+forgedlocality denied. UI SSH panel retains existing5profiles. Debug quit confirmed; exactDebugserverPID stopped and samebinary --ensure restarted with newepoch/sameinstallation. Headless profilelist succeeds with same5IDs; bindingbytesunchanged. `--restart` only replaces a DIFFERENT build; first samebuild restart probe timed out waiting for epoch change due incorrect harness assumption, no application bug. CLI server.info median20samples changed0.147ms->3.016ms; no performance change needed from this bounded observation. Production Ibudo untouched.

Worker next phase is server-owned connection/master/PTY records and queryable connect/disconnect outcomes, then helpers/CWD/transfers and native activation. Persist managed identity/tombstone in or beside terminal ledger so restart cannot reinterpret old managed terminalID as a generic shell. Owner environment uses owner whitelist/SSH_AUTH_SOCK, never viewer environment. Root no active tests/build; Debugclosed/newhelperrunning.


## Connection owner verified checkpoint

Nine Go files in `.build/ssh-connection-manifest.json` implement owner master/ordinary interactive PTY and once-only connect/disconnect receipts. Immutable stored revision and owner-only environment; managed tombstones prevent local shell recreation. SPEC+QUALITY APPROVE. Full Go race18.459s, focused1.992s, vet pass. Root independently verified nine hashes, gofmt and diff-check. No Swift source changes in this checkpoint.

Actual mini socket acceptance with GUI absent passed: lost submit resolved, duplicate same resource, two→zero viewers survives, samePID reattach with remote shell response, stale generation rejected, explicit disconnect. Separate current helper/private Debug DB backup, fixture helper exited; production and Debug services untouched. Evidence `.build/ssh-connection-real-mini.log`; probe `.build/server-panel-acceptance/ssh_connection_socket_probe.py`. Direct Go build lacked libghostty includes; documented script wrapper build passed. No root builds running.

Next worker phase: helper/CWD/transfer ownership, protected insertion and native activation. Add exact-generation final close/reset operation distinct from disconnect: ordinary exit/disconnect retains replay, GUI detach preserves live connection, explicit pane close finalizes terminal resources while keeping managed identity tombstone. Review explicitly accepts replay retention in dormant checkpoint but native release must not be forgotten. Final actual GUI quit/reopen same-mini-connection acceptance is still open. Snippets/Activity remain pending; Git remote PR timeout remains unresolved.

## Helper, CWD and filesystem verified checkpoint

Final 25-file `.build/ssh-helper-manifest.json`: 16 Go, eight embedded shell assets, one build script. Go now owns catalog/install, authenticated primary/filesystem transports and private CWD channel. Scripts match decoded native bytes and participate in server fingerprint. `ssh.files.request` uses retained exchange. Exact-generation `ssh.close` finalizes terminal/emulator storage and retains managed tombstone; ordinary disconnect keeps replay. Native close/reset wiring remains pending.

SPEC and QUALITY APPROVE. Fixed two proven findings: clear advertised capabilities on required transport loss while keeping SSH connected; validate encoded frame before registering pending/history, so 33 oversized rejections cannot strand request slots. Both regressions reproduced red then passed. Full server race 17.477s and remote module all packages passed; final focused helper-loss race 2.069s and full sshclient race 3.446s passed. Root checked every manifest hash, gofmt, nine shell syntax checks and diff-check. No Swift changes. Evidence `.build/ssh-helper-{server-final,remote-final,capability-red,capability-green,oversize-red,oversize-green}.log`.

Fresh Debug build v3 and deep strict signature verification passed. Actual GUI startup retained five profiles; new terminal printed IBUDO_HELPER_BUILD_OK and exited normally. Final packaged actual Debug service probe used default bundled helper root, created its own mini resource, and preserved same PID/helper session/CWD/files/shell input across actual GUI quit. Disconnect, close, repeated close, managed/generic reattachment denial passed. `.build/ssh-helper-packaged-acceptance-v3.log` and `.build/ssh-helper-debug-build-v3.log`. Initial probe expected wrong error event; corrected probe passed v2 and final v3. Debug GUI CLOSED, current helper running; production untouched. No root builds/tests active. CUA binding debugApp exists, completion summary sent; rewriteDocumentation after compaction.

Worker /root/ssh_implementation continues remaining Git/upload/tool integration, native async profile/runtime adapters and protected insertion. Source held until root checkpoint commit. Root owns docs/Kaneo/memory/GUI/commits. Final native managed-SSH panel workflow and quit/reopen same visible mini session remain required. No complete IBD-11 claim; Git remote PR timeout and Snippets/Activity still open.

Formatting audit before helper changes: all 70 committed Go files gofmt-clean; all 116 Swift files lint exit0 with 11 style warnings using `.build/ssh-swift-format.json`. Default and xcrun formatter reject existing `.swift-format` missing orderedImports.shouldGroupImports; prior compatible config adds that key only. Do not modify repository formatting config as unrelated cleanup. All new helper Go files separately verified.


## Git and transfer review checkpoint, 2026-11-12

Worker held18files in `.build/ssh-transfer-manifest.json`. Server race14.951s/helper all-package race/server+sshclient vet passed. Full helper vet has known untouched actions.go106 failure. No Swift in this checkpoint. Sol spec found same-file replacement bypass through different host aliases/ports. Root corrected ssh_copy.go to use same-connection path shortcut and always compare destination revision across connections. Root added actual-helper regression with two connections differing by address/port; red `.build/ssh-copy-alias-red.log`, green all TestSSHCopy race2.011s `.build/ssh-copy-alias-green.log`. Manifest two hashes updated, all18hashes/gofmt and diffcheck verified. Fresh spec recheck then quality required before commit.

Root actual-mini acceptance on immutable `.build/ssh-transfer-probe-v2/terminal-server` passed GUI absent/zero viewers, discovery/status/stage/unstage, accepted/lost-ack Git receipt, 230400byte chunk upload with duplicate chunks and lost commit ack, server-owned copy with matching digest, stale helper session denial. `.build/ssh-git-transfer-real-mini-v2.log`. V2 binary predates alias fix; that correction has separate regression evidence, final built checkpoint still needs reacceptance. Initial harness used unsupported rm --cached; corrected to native --literal-pathspecs reset --. Isolated server stopped and own unique mini fixture removed. Script `.build/server-panel-acceptance/ssh_git_transfer_socket_probe.py`.

Worker adds native contracts/adapters/restore and tool messages in separate files outside this manifest. Do not commit those pending changes with transfer checkpoint. Root owns ssh_copy.go/test until review complete; other manifest files held. IBD-11 incomplete. Latest user requires every new delegate standard/default tier; T3 options explicitly serviceTier default.

Sol specification recheck APPROVE after alias correction, all18manifest hashes verified. Quality review is next. Worker owns shared DerivedData for focused native resource projection/restore tests; root must not build Xcode concurrently.

Delegation clarification: user questioned nested SSH agents. Current native agent roster has no SSH-worker children; worker reports none this resumed turn and retained checkpoint says no worker delegation. Earlier tool history not independently audited. Root explicitly instructed SSH worker not to spawn/delegate any agents and to leave all review/delegation to root. Preserve this rule in future worker briefs.


## Transport request budget blocker

Sol quality review found4096history cap leaves filesystem/Git clients unusable without renewal. Root verified cap exists on both helper and client; no eviction/limit increase acceptable. Existing worker now implements distinct pre-dispatch ErrRequestBudget, retiring transports that drain accepted work, filesystem replacement retaining helper/CWD session, and Git binding renewal/retry only on guaranteed undispatched budget rejection. No nested delegates. Manifest expands for this fix; prior quality approval absent.

Root attempted actual257MiBcopy on immutable v2, `.build/ssh-large-copy-red-mini.log`, script `.build/server-panel-acceptance/ssh_large_copy_socket_probe.py`. It timed out at harness300s while still receiving23724032of269484032bytes, well before4096request boundary. This is throughput-limited acceptance, NOT reproduction or proof of budget bug. Finally stopped own server and removed own mini fixture; final absence check follows. Worker uses actual bundled helper warmed4094smallreads then220KBcopy to cross real4096cap efficiently, plus Git/draining/no-replay regression. Need root rerun standard mini script against corrected binary, fresh reviews and commit.

Rollover implementation now26files in refreshed `.build/ssh-transfer-manifest.json`, source held. New immutable probev3 SHA25648dfbdcd3ab571ce9847b38e4b020297d888100818bad1417356793b0210fb47. Local actual4096boundary copy/source-change regression5.812s, accepted concurrent Git commit/no-replay4.507s, client admission/no-wire/drain4.220s. Full server race22.516s and helper allpackages pass, logs `.build/ssh-rollover-{copy-tests,git-tests,client-tests,server-full,remote-full}.log`. Root checked26hashes/gofmt/diff. Root standard mini probev3 currently running, `.build/ssh-git-transfer-real-mini-v3.log`; no Xcode build. Large-mini fixture absence confirmed. Fresh quality recheck required before commit. Expanded manifest includes incoming tool request/reply client primitives needed by client.go, excludes unfinished server ssh_tools.go/tests and all nativeSwift.

Root standard-mini v3 acceptance PASS exit0 with same checks asv2 and own cleanup. All test/build jobs now stopped. Quality recheck next; then selective26-file checkpoint commit only if approved.


Latest quality recheck found final reply vs done select race in sshclient.next. Root fixed only client.go + retirement_test.go: on done selection check queue before returning close error; all delivery paths share credit accounting. New regression queues ack/closesdone during evaluation of second select after initial emptyqueue check. Old code failed attempt0 `.build/ssh-retirement-reply-red.log`; full sshclient race3.559s `.build/ssh-retirement-reply-green.log`, all server TestSSHCopy|TestSSHGit race10.867s `.build/ssh-retirement-server-green.log`. Two manifest hashes refreshed; all26gofmt/hash and diffcheck verified. No root jobs. Fresh narrow quality recheck pending before selective checkpoint commit. Worker continues separate native restore/reset adapters; no GUI/native cutover yet.

Final quality recheck APPROVE all26hashes. Exact reviewed26-file source snapshot plusHEAD independently compiled tests and built v4, SHA2561887b3821348086492b0ee49a2b0688ef6dd0c6de10bd63b0ed9446d52b60a0c; snapshot removed. Selective checkpoint commit follows; native/toolserver edits remain excluded. No root build/test active.
