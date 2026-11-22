# Panel service final acceptance

Branch `feat/server-panel-services`, existing checkout. Final acceptance passed at 15:56 UTC; the sections below preserve intermediate evidence and superseded gates. User directed continuing implementation rather than forcing difficult commit splits. Latest narrow commit `25e0d5fd` handles exchange capacity during restore; `ccf7d8b6` preserves cancelled profile-read receipt cleanup.

## Activity, verified

Go owns history/query, recording, correlation and bounded traces in the existing database. Client diagnostics retain separate attribution. Existing Sol reviews and server race runs are recorded in the observability audit and Kaneo IBD-14. `.build/snippets-activity-headless.log` verifies cross-process changes, lost acknowledgement without duplicate mutation, restart reconciliation, redaction and zero recording failures. `.build/activity-native-headless-after.json` records one GUI-closed owner terminal exit and matching trace; the same event was observed after reopening.

Final audit found the owner `activity.health` endpoint was absent from native diagnostics. Added a typed, identity-checked read and separate Owner recording section in the panel/copied report. All counters are required; absent data stays unknown or failed. Raw diagnostic strings are reduced to fixed codes. Sol approved the seven-file correction. `.build/activity-owner-health-swift.log`: 17 service tests pass. `.build/activity-owner-health-panel.log`: 14 panel tests pass. Final signed build `.build/ssh-protected-signed-build-v3.log` passes. Repository file_length: 1684 files, 67 warnings, zero errors in `.build/panel-final-file-length.log`.

Native checks on 2026-11-12 around 15:09 UTC: Activity refresh retained 36 unique rows with no duplicate IDs and preserved expanded owner details. Diagnostics showed zero owner recording, pending, dropped and trace-write counters. Copy report succeeded; pasted into an empty composer solely for inspection, confirmed separate owner counters/client writer and no protected probe marker, then cleared without sending. There are no native history filter or clear/acknowledge controls to invent; existing filtering is verified at the service boundary.

## Protected SSH delivery, verified

Opt-in `SSHProtectedOwnerSignedAcceptanceTests` uses the signed actual IbudoDebug host and private protected socket, without Keychain access. It verifies preflight, one delivery, reuse rejection and cancellation of a fresh preflight. `.build/ssh-protected-signed-runtime-v4.log` passes. Independent mini reader `.build/ssh-protected-owner-runtime-v4.log` confirms the exact 17-byte public marker digest and finalizes its own connection.

Initial preflight failed because rebuilding the signed bundle replaced the helper on disk while its older process remained alive. A temporary standalone Security probe reported -67034, "the code on disk does not match what is running". Restarting only the verified Debug helper path restored peer validity. No application code or trust policy change was needed. The independent reader initially expected 16 bytes for the 17-byte marker; that probe bug was corrected before the successful rerun. Test phase markers were removed. Production Ibudo was untouched.

## Remaining

Finish current native SSH recovery/connect, Git/Files recheck, same-resource GUI quit/reopen and acknowledged close. Earlier transfer, tool-comment, profile, restore and close evidence remains valid and should not be restarted wholesale. Snippets IBD-13 is verified but shares uncommitted composition with SSH/Activity. Commit a coherent verified boundary when these checks settle; no push or merge authorized.

## Final SSH restore correction, 2026-11-12 15:29 UTC

Native reopening twice reproduced Files "Listing failed" with the same connected, Ready terminal. Refresh succeeded. Both owner and GUI traces showed `ssh.exchange.begin` returning `busy` during restoration at the eight-slot exchange bound. This occurs in ordinary restoration, so resetting data would only hide it. `SSHProfileExchange` now waits up to two seconds for explicitly rejected allocation, with cancellation between attempts. Uncertain begins and accepted submissions never replay; detached single-begin receipt handling preserves cancellation cleanup.

Regression `.build/ssh-exchange-capacity-red.log` failed with four expected issues; `.build/ssh-exchange-capacity-green-v2.log` passes all 12 tests, including permanent saturation, cancellation and mutation receipt preservation. Sol specification and quality rechecks approve. Two changed Swift files formatted and strict lint passed using the existing compatible `.build/server-panel-swift-format.json`. Fresh signed build `.build/ssh-exchange-capacity-debug-build.log` and deep strict signature verification pass. Repository file_length `.build/panel-final-file-length-v2.log` has 1684 files, 67 warnings, zero errors.

Fresh native GUI reopens twice load Files without Refresh, first at home and then at `/Users/asyl/Documents/test-prs`. The exact owner/resource/generation/helper session survives. Terminal visibly prints `IBUDO_FINAL_RESTORE_OK`, CWD follows the command, Git shows clean `main`, 14 history entries, and four PRs with passing checks after Refresh. Evidence `.build/ssh-final-after-reopen.json`, `.build/ssh-final-native-git-small.png`, `.build/ssh-final-native-files.jpg`. Native Close removes the test pane only after acknowledgement; `.build/ssh-final-native-close.json` reports the same resource closed/disconnected, and `terminals.json` independently retains its closed managed tombstone. No production changes or remote repository mutations.

Remaining is final evidence reconciliation and the shared native SSH/Snippets/Activity integration commit. IBD-14 is done in live Kaneo, alongside IBD-8/9/10/12/13. SSH IBD-11 and parent IBD-4 stay active until reconciliation finishes.


## Native tools and profiles, 2026-11-12 15:38–15:46 UTC

The current native managed mini tool check delivered a Neovim comment to the correct composer draft and emitted a success trace. Palette navigation to a remote buffer initially failed while the acceptance marker made its current buffer dirty. Undoing the marker allowed navigation without changing application code. The test comment was removed and Neovim closed without writing to the repository. Evidence `.build/ssh-final-tool-native-traces.json` and `.build/ssh-final-native-comment.jpg`.

Native Import selected `.build/server-panel-acceptance/ssh-native-profiles/config`, showed one accepted profile with no warnings/rejections, and imported `ibudo-native-import-fixture`. Search found it; favorite changed to Remove favorite; Edit saved the renamed fixture. Evidence `.build/ssh-final-native-profile-edit.jpg` and this thread's native tool observations at positions 5838–5849. Deletion removed the disposable row from the existing Debug database, independently confirmed read-only, but its stale row remained visible. `.build/ssh-profile-delete-stale-row.jpg` records the regression.

The credential-free deletion composition omitted the existing profile refresh callback. It now requests that refresh on MainActor only after successful owner deletion. Credential-linked deletion retains its existing callback. Sol specification and quality approve the exact two-file correction. `.build/ssh-profile-delete-refresh-build.log` records a fresh successful Debug build; current source hashes match both reviews. Strict deep bundle signature verification passes.

## Integration checkpoint and remaining GUI gate

All 157 changed Swift and 38 changed Go sources are formatter-idempotent, recorded in `.build/panel-integration-format-final.json`. Swift formatting uses the previously established compatible `.build/server-panel-swift-format.json`; this is formatting validation, not a claim that unrelated lint style findings were fixed. Fresh repository file_length passes across 1684 files with 67 warnings and zero errors in `.build/panel-integration-file-length-final.log`. `git diff --check` passes, and the terminal-server build fingerprint matches current source. Prior focused tests, complete owner race checks and native acceptance remain recorded above and in linked reports; these were not repeated without source changes.

The final deletion refresh GUI retest is **not yet verified**. Computer Use fails before returning IbudoDebug controls with ScreenCaptureKit -3812, invalid parameter. The failure persists after a tool-session reset and after the user confirmed the Mac was unlocked and ended RustDesk. RustDesk causality is unproven. No UI automation bypass or production restart was attempted. Native import/edit/favorite already passed; do not repeat the whole migration to recover this one missing check.

Next: reconnect Computer Use when available, confirm the fresh Debug process, import the disposable fixture again, delete it, and observe its row disappear without switching panels or refreshing. Independently confirm database absence. Then mark IBD-11 and parent IBD-4 done and update their memory. Shared SSH/Snippets/Activity integration is a coherent code checkpoint even while this final native gate remains open. No push or merge is authorized. IBD-5 remote setup and IBD-6 Linux remain intentionally deferred.


## Final native acceptance passed, 2026-11-12 15:56 UTC

Computer Use recovered on the next user-requested retry. No application, permissions or security changes were needed; the source of the temporary capture failure remains unknown. The running Debug process started at 16:47:36 WAT, after the reviewed binary built at 16:46:58 WAT.

Created `ibudo-delete-refresh-acceptance` with loopback address and no credentials through the native Create form. Search displayed it; native Delete confirmation removed it. The next observation displayed **No matching profiles** without any refresh, panel switch or reopen. A read-only query independently confirmed zero rows for this fixture and both names of the earlier imported fixture. Evidence `.build/ssh-profile-delete-refresh-acceptance.json` plus the native accessibility tree and screenshot in this conversation.

All IBD-4 acceptance gates are now satisfied: server-scoped Files/Git/SSH/Ports/Snippets/Activity, owner-side operations with GUI absent, preserved native mini workflows, unavailable/stale rejection without viewer execution, and the final deletion presentation regression. Earlier Sol and test evidence remains linked above. No implementation changes followed the final signed build; the final integration commit includes the previously verified pane-context resource/close-pending methods with their calling composition. Working tree should be clean after checkpoint commit.

Close IBD-11 and IBD-4 and record the final integration commit in Kaneo and Basic Memory. Remote connection setup IBD-5, Linux installation IBD-6 and shared-layout persistence remain separate. No push or merge performed.
