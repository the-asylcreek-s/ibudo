# Independent native panel parity audit

Status: audit pass concluded; full acceptance remains incomplete and parity sign-off is blocked. Baseline `34841c4a`, branch `feat/server-panel-services`, existing checkout. No application source changes, ibudo commits, push, merge or production interaction. Native UI actions use CUA against IbudoDebug. CLI/service probes corroborate the UI and do not count as native acceptance.

## Readiness

Full parity is not established. Three confirmed defects are tracked under IBD-4 as IBD-16, IBD-17 and IBD-18. Kaneo access was restored and the missing finding plus final parent checkpoint were posted and read back. Historical done statuses and the narrow close acceptance do not establish whole-app parity.

## Approved scope

Read IBD-4, IBD-8 through IBD-14, their relations/descriptions, `docs/plans/2026-11-12-server-panel-services.md`, `docs/checkpoints/2026-11-12-ssh-close-recovery.md`, `docs/checkpoints/2026-11-12-panel-final-acceptance.md`, and the IBD-11 Basic Memory checkpoint. Go owns services and managed sessions; clients own rendering/interaction. Existing stores/settings/credentials remain authoritative. Direct owning-installation protected assistance stays local. Foreign viewers cannot retrieve/insert/manage protected owner credentials. No local fallback for stale owners.

Remote native viewer setup IBD-5, Linux IBD-6 and shared-layout ownership are intentionally deferred. Ports is scoped to the selected persistent server owner. Selecting an SSH mini terminal does not make Ports scan mini. Do not invent that requirement.

## Workflow matrix

V = observed native behavior with corroboration where material. P = partial, with specific gaps. U = not independently verified. S = source/test corroboration only. D = approved deferral. A broad row never means every possible combination passed.

| Area | Local/owner | Managed mini | Remaining coverage |
| --- | --- | --- | --- |
| Files CWD/navigation | V CWD follows, nested search/open, hidden filter | V CWD follows and remote listing | Noise filter, rapid switching stress |
| Files previews | V text, external edit/live-created file, binary unsupported, actual cyan PNG pixels, bounded large preview showing2097152/3240000 bytes | V text and headless-created marker | Remote image/large preview variants U |
| Files actions/mutation | V native upload source and native download verified by marker | V upload/download, exactly 1 copied/0 failed | Existing local external-editor/open actions, remote search |
| Transfer cancellation/errors | V invalid destination disables Copy; pre-submit Cancel | V active128MiB upload Cancel reports0 copied/0 skipped/0 failed/1 cancelled; no matching remote partial file | Raw missing-folder error is a defect; concurrency/owner-loss mid-copy not yet tested |
| Git discovery/status/history | V local status/diff/history/branch and PR checks | V remote clean main,14 history entries,4 PRs/passing checks | PR details/open routes not fully covered |
| Git stage/commit/hunks | V Stage/Unstage/Commit; exact one-of-two hunk staged | V Stage/Unstage and direct index/worktree verification | Mini commit/hunks |
| Git branches/stashes/conflicts | V stash create incl untracked/Apply; conflict marker safeguard, Use current, then stage | V create parity-native-branch; test-prs branch restore main | Local branch creation, mini stash/conflict |
| PR checkout | V PR12 -> clean p3/3323836,10998ms; native branch picker -> clean main | Defect IBD-16:126556ms, busy storm and refresh failure; eventual clean p3; native branch return main1975ms and direct clean-main verification | Minimized cause unresolved; PR create/close/merge not exercised to avoid changing unrelated PRs |
| SSH profiles | V create/search/favorite/Edit/Save/import; GUI-reopen persistence; owner-restart Retry refresh recovery | Owner service | V both disposable profiles deleted, absent on revisit/database and after GUI reopen |
| SSH connect/reconnect/pending | V disposable slow-handshake profile starts and closes, owner disconnected/closed true/exit130 | V Ready/input/CWD; real transport-timeout Reconnect creates fresh session while retaining ended pane | V remote nvim buffer discovery/open current, create/search/open/delete source comment; true unknown-ack state U |
| SSH pane close | V pending close success | V acknowledged Ready close; retired-epoch close beside fresh Ready preserves exact current resource/helper | IBD-17 false failure Activity despite success |
| Tab/workspace close | V disposable workspace create/rename/delete; closes exactly1 managed resource and preserves2 other connections | V workspace owner close | Explicit tab chrome close U; last-pane Close intentionally returns last_pane_rejected |
| Ports | V owner label asyl-book.local, disposable58917 listener/Refresh/Copy/Open; HTTP GET200; exact browser URL inspected and fixture tab closed | V selecting mini retains Book owner | Owner outage while Ports visible U |
| Snippets | V create/edit/title/body search, terminal Paste, focused-composer palette insertion, reopen persistence, delete Cancel then confirmed immediate removal | V terminal insertion | Stale captured target / unknown mutation feedback U |
| Activity | V history/details/owner attribution, failed SSH process_exited, zero counters with distinct owner/native diagnostics; headless unique IDs | V Git/close correlation | Copy report invoked; clipboard contents U. Attention and full restart dedup U; intentional close wrongly reports failures |
| GUI quit/reopen/headless | V GUI absent: Files/Profiles/Ports/SnippetCRUD/Activity history+health | V exact resource/helper preserved; shell creates headless.txt with GUI absent, reopened preview shows marker without Refresh | V headless local owner Git discover + leased stage; independent index confirms file. Managed headless Git U |
| Real owner restart | V stable serverID/new epoch; visible unavailable; Profiles Retry recovers | V retired plus fresh resource coexist, old close leaves current unchanged | All-panel outage/error recovery stress U |
| Presentation | V visible dark layout, binary unsupported, remote preview unavailable after origin close, copy validation/recovery | V unavailable terminal and reconnect details readable | Alternate theme/light rendering U |
| Foreign owner restrictions | S independent Swift protected-owner authorization test and Go protected-owner race tests pass | D native remote viewer setup | No foreign native setup or Linux parity claimed |

## Confirmed findings

### IBD-16, managed PR checkout contention

[Bound managed mini PR checkout contention and expose progress](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/oqdwfez5qzvy9wp3nzbhvn11), assigned Omokugbo Boro, bug, linked under IBD-4.

Native mini -> `/Users/asyl/Documents/test-prs` -> Git History/Stash/PR -> Refresh PRs -> PR12 Checkout. Initial checks load. Checkout reaches clean p3 at3323836 but takes126556ms. Captured734 `ssh.git.lease.acquire` busy failures. Automatic refresh fails `git_execution_unavailable`,119066ms. Second attempted checkout fails `github_checkout_not_applied` after31696ms. Sidebar remained main during wait. Native branch picker later returns main in1975ms, terminal and independent SSH confirm clean main.

Evidence `.build/independent-parity-audit/git-busy-traces.json`, `mini-git.jpg`. Inspected `ServerSSHGitTransport.swift` retained GitHub scopes, `ServerGitOperationScope.swift` lease retries, `TerminalServer/host_git.go`, `ssh_git.go`. Exact cause remains unconfirmed. Recommended correction is to prevent same-workflow lease contention and expose bounded pending/cancel/error state. Increasing global bounds or resetting data is not justified.

Local PR12 checkout separately passed in10998ms. Direct Git confirms p3/3323836 with clean worktree; native branch picker search main + Return restores clean main.

### IBD-17, intentional close appears as failure

[Classify acknowledged SSH close as intentional in Activity](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/wj50bibm92yz6r7ily5p08y6), assigned Omokugbo Boro, bug, linked under IBD-4.

Deliberate Ready mini pane Close at17:27:20UTC succeeds. Native Activity expands owner `ssh.connection.disconnected` success, owner `ssh.helper.lost/helper_unavailable` failure, owner `terminal.exited` failure, and client `ssh.startup.warning/remote_services_unavailable` failure offering Retry. Warning duration298989ms describes completed session lifetime as startup. Previous acknowledged close has same pattern.

Evidence `.build/independent-parity-audit/deliberate-close-traces.json`. This is misleading failure classification, not proof close failed. Smallest recommended correction is to carry intentional shutdown through helper/terminal/startup reporting while preserving actionable unexpected loss failures.

### IBD-18, missing destination exposes raw remote-files error

Native Copy files -> This Mac to mini -> valid disposable source -> nonexistent destination `/Users/asyl/ibudo-parity-audit-20261112/missing-parent/child` -> Return. Copy correctly stays disabled, Retry folder appears, but message is `The operation couldn’t be completed. (IbudoCore.SSHRemoteFilesError error 0.)`. No reason or useful path recovery is provided. Cancel closes without copying.

Evidence `.build/independent-parity-audit/transfer-missing-destination.jpg`. Map typed missing-folder/permission/connection errors to plain presentation messages; keep diagnostics separately. Do not create arbitrary directories or execute locally. [IBD-18](https://kaneo.asylcreek.xyz/dashboard/workspace/vuXrguO6gC9SwhW2E4k1YpgtZxJlec9x/project/wea193uincvl4g1r1d2al2h1/task/oln3mzoa2igxma32ahdxbbtv) created after access recovery, assigned Omokugbo Boro, To Do, bug, linked as an IBD-4 subtask.

## Important observations and corrections

- Profile Edit is working. Early AX menu attempts did not open it; reliable menu selection e+Return did. Provisional concern withdrawn.
- An earlier alleged unexpected disconnect at17:17:38UTC was an actual successful `pane.close` from a tab-selection click hitting Close. Do not report it as spontaneous loss.
- Separate real idle exits at17:46:22UTC affected two managed mini resources with exit255. Native terminal says `Read from remote host10.0.10.10: Operation timed out`, `client_loop: send disconnect: Broken pipe`, shared connection closed. These predate local-pane close at17:51:09UTC. Cause is unresolved and not attributed to app code. Reconnect later returns Ready.
- CUA dynamic AX indices and async snapshots need refresh; menu coordinate fallback worked. Tab titles can place Close under an AX click. Verify actual traces before classifying an action.
- Explicit last-pane Close returns `last_pane_rejected`, intentionally leaves pane. Workspace deletion is separately verified. Tab hover-close was not exposed during CUA attempts, so tab-close parity remains unverified.
- Before real Debug owner SIGTERM, exact executable/state-dir were checked. Automatic replacement changed epoch and retained serverID. Profiles visibly showed refresh failure, then native Retry recovered. Retired close preserved exact fresh helper/resource. No production PID was signalled.

## Evidence and cleanup ledger

Evidence directory `.build/independent-parity-audit/` contains screenshots, private Debug-only probe client, headless assertions/results, resource snapshots, Git busy traces and deliberate close traces. No tokens are captured. `headless-results.json` asserts GUI absence, same resource/helper, remote created marker, owner services and unique Activity IDs.

Fixtures: local `local/`, `git/`, `conflict/`, `ssh-config` under evidence directory; remote `/Users/asyl/ibudo-parity-audit-20261112`. Git fixture commits are only in disposable repositories, not ibudo. Local and mini test-prs restored clean main. Sparse128MiB cancel source removed after final checks. Remote matching transfer partial file query returned none.

Disposable DB records removed: both audit profiles via native confirmation, audit snippet via native confirmation, headless snippet through owner service. Native list, read-only DB and GUI reopen confirm profile absence. Audit comment and workspace removed natively. All audit SSH panes/previews closed. The extra Tab2 was removed through exact Debug local-control workspace_tab.close, with bundle identity/app boot/context verified first. This is cleanup evidence, not native tab chrome acceptance. Existing ibudo-native-profile-fixture remains.

Runtime fixtures HTTP58917 and slow-handshake58918 stopped through their exact exec sessions. lsof confirms neither port listening. Remote audit directory removed only after verifying its disposable Git fixture. Both local and mini test-prs finish clean main. Local fixture repositories remain under the evidence directory for reproduction; no active processes use them. No settings or credentials changed. Final cleanup snapshot confirms one workspace tab, one pane, zero live managed resources, unchanged34841c4a. Native final screenshot and GUI reopen show the original local terminal at /Users/asyl/Documents/ibudo and preserved profiles.


## Final corroboration and limitations

- Native remote nvim buffer discovered at `/Users/asyl/ibudo-parity-audit-20261112/remote.txt`. Palette Open current opens the remote preview. `:IbudoComment` creates the audit comment; palette search finds L1 and opens the correct source marker. Marker popover Delete removes only that comment. `:q!` returned to shell without writing. Screenshot then shows a later transport failure `Read from remote host10.0.10.10: Can't assign requested address`, Broken pipe, shared connection closed. Independent SSH subsequently reconnects. This is a second observed transport loss, with cause unresolved. No claim it is caused by the app.
- Evidence `mini-nvim.jpg`, `comment-form.jpg`, `tools-comments-traces.json`; successful remote tool and source-open spans corroborate native behavior. One earlier paste displayed corrupted bracket wrappers, then isolated printf and nvim pastes worked. This single unminimized observation is unresolved, not a confirmed app defect.
- Independent `swift test --filter SSHProtectedOwnerAuthorizationSwiftPMTests` passes1 test. `./scripts/build-terminal-server.sh go test -race -run 'TestSSHProtected' ./...` passes. Logs retained. Initial direct Go invocation lacked ghostty/vt.h; the project wrapper succeeds. Foreign-viewer native setup and actual protected secret delivery were not exercised.
- `headless-git.py` asserts IbudoDebug absent, owner Git discovery and leased add complete, then direct cached diff confirms exactly audit.txt. Owner lease released. `headless-git-results.json` retains request/results. This supplements the earlier GUI-absent Files/Profiles/Ports/Snippets/Activity/managed shell checks.
- Diagnostics Copy report was invoked, but its clipboard contents were not independently read. Visible writer diagnostics show available, pending0, cumulative dropped0, historical failure none. Copy contents remain U.
- Profile deletion initially leaves a confirmation-needed Activity event labelled Blocked. This alone does not indicate deletion failed: both DB records are absent and remain absent after reopen.
- No app source changed, so no new build or Swift file_length run was needed. The audit uses the supplied signed build; protected-owner tests are separately recorded. No prior-suite results are represented as rerun here.

## Outstanding acceptance work

The user requested a complete parity check. This pass finds release-blocking behavior and substantial native coverage, but does not fulfill exhaustive parity acceptance. Do not mark IBD-4 done based on it. After IBD-16 and IBD-17 are corrected, run one focused acceptance pass covering the remaining U/P matrix cells, especially tab chrome close, active-copy owner loss, rapid target switching/stale-result rejection, all-panel owner-outage recovery, mini commit/stash/conflict, PR detail/create lifecycle using a dedicated disposable PR, and alternate theme rendering. No unrelated PR was changed to manufacture coverage. Unknown-ack recovery was not independently induced.

Kaneo access initially failed during the audit. After access recovery, duplicate searches returned no matches; IBD-18 was created, assigned, labelled bug and linked under IBD-4. Final parent comment lop6a54fhvn5k0ay48jac7a6 links this local report and records the readiness verdict, remaining acceptance work and cleanup. Task fields, relation, label association and parent comment were independently read back. Basic Memory retains the audit checkpoint.

Recommendation: fix the reproducible managed PR checkout delay/contention first, then correct intentional-close failure reporting and the raw transfer error. Preserve the current evidence and rerun only the affected flows plus the explicitly unverified acceptance cells. Do not broaden the close reconciliation fix or reset user data based on these observations.
