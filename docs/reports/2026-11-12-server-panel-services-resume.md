# Server-panel implementation resume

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

## Active implementation

/root/ssh_implementation owns IBD-11 full Go/Swift/storage/terminal/helper integration and tests. Fresh agent received full contract and Sol plan. No other implementation worker active. Do not edit owned files or run competing shared DerivedData builds; coordinate. Root has no active build. SSH Kaneo now in-progress.

SSH prerequisites: shared sibling advisory DB lock (Swift exclusive bootstrap/migration/recovery, Go shared operation open-close), persisted validated schema12 readiness binding, no Go migration/recovery/CREATE; explicit managed attach NEVER generic get/create local shell. Go owns master/PTY/helper/CWD/transfers; owner keys/agent/env; viewer detach doesn't destroy connection; explicit disconnect does. Direct local credential capability must not trust claimed isLocal/UID through future forwarding. Native protected Keychain policy retained. Root GUI quit/reopen same mini connection required.

Snippets/Activity pending. Sol read-only plans saved and Kaneo guidance updated. Snippets existing schema/IDs/exact body/order, async native actions, large-content pagination/chunks. Activity no schema migration, reserved metadata producer attribution, bounded active-sidebar history polling, mutable rows merged byID, server host facts/client diagnostics separate.

## Tracking

Workspace vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x; project wea193uincvl4g1r1d2al2h1; parent ljga3rz9tbu8hrp6n1ac98xe remains in-progress.
Git s7p2x9ftkqgn6t49szpo3515 in-progress. SSH yidca8hlvbjlk6fi37rdkm29 in-progress. Snippets kcdra327cizpc6o3rqmgwkmt to-do. Activity dmy88yhhhkrj64udg8mllumo to-do.
Basic Memory knowledge note projects/ibudo/Ibudo Git server bridge - IBD-10 acceptance checkpoint.md UUIDd3ed2c76-838e-41f9-9055-487f067c9a0b. Read current checksum before updates. Jotty https://jotty.asylcreek.xyz/note/d3ed2c76-838e-41f9-9055-487f067c9a0b. Follow remember+Kaneo skills readback.

## Runtime/tools

App ~/Library/Developer/Xcode/DerivedData/ibudo-dev/Build/Products/Debug/IbudoDebug.app. Socket ~/Library/Application Support/IbudoDebug/server/server.sock. Bundled helper app/Contents/Helpers/IbudoTerminalServer.app/Contents/MacOS/terminal-server --socket ... --state-dir ... --restart. Recheck PIDs; production untouched. Shared DerivedData from justfile, coverageNO, serial.
CUA initialized binding app; after compaction rewriteDocumentation. Latest completion summary Closed diagnostic client; app isRunning false observed. Local fixtures .build/server-panel-acceptance/git (changed tracked file+untracked, retained stash), git-conflict(clean resolved commit), files. Python listener from earlier Ports stopped; script remains.
Use tools ALL_TOOLS discovery with narrow names/descriptions. BasicMemory bm_search/read/write/edit projectknowledge. User authorization persists; no permission needed for implementation, restarts or commits. Only unresolved optional user question is mini network filter status.
