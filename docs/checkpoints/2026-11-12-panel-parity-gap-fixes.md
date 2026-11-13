# Panel parity gap fixes

Scope: IBD-16, IBD-17 and IBD-18 from the independent panel audit. Branch `feat/server-panel-services`. These fixes do not establish exhaustive panel parity.

## IBD-18: remote destination errors

Commit `979440f5` maps typed missing-folder, permission and connection failures to actionable picker messages.

Native IbudoDebug acceptance used This Mac → mini. A missing destination explained the failure and kept Copy disabled after Retry. A valid destination enabled Copy. Cancel closed the picker. Independent SSH verified that neither the missing directory nor destination file was created. All 20 picker tests passed. Sol approved.

## IBD-17: intentional managed SSH close

Commit `11f68b10` classifies acknowledged managed SSH shutdown as intentional across owner helper/terminal events and client startup reporting.

Native Ready-pane Close and disposable workspace deletion removed the intended sessions. Activity showed successful SSH disconnect, helper ended and terminal exit, with no startup-unavailable retry warning. Owner readback confirmed closed sessions despite signal exit 130. Other sessions remained. A remote `exit 42` retained failure classification. All 60 close-policy component tests, focused startup tests and the full Go race suite passed. Sol approved and rechecked.

Tab-specific close has component coverage; the native hover-only tab Close control was not exposed reliably. Workspace deletion also showed that a separate local terminal signal exit still appears Failed. This local-terminal issue is outside the managed SSH fix.

## IBD-16: PR checkout

The checkout workflow releases its retained GitHub lease before panel refresh, permits ordinary reads without a competing mutation lease, retains the captured execution bundle through refresh, and presents pending/cancel/uncertain states without replaying accepted mutations. Cancelled metadata reads no longer invalidate the repository capture; interrupted mutations retain uncertainty protection.

An initial native PR12 checkout on mini reached clean `p3` at `3323836edf3476eda94be9c74d5ca137768e03c8`. Branch/history updated, and mutation refresh completed in 1252 ms. The action completed in about 14.9 seconds, versus the audit's 126.6 seconds. Native branch selection restored clean `main`.

A later native Cancel check exposed another wait: mutation refresh finished, but repository-wide drain could not complete under repeated watcher refreshes. The Cancel button acknowledged the request and remained on Cancelling checkout. This reproduction had zero lease-busy errors. The correction uses the existing coordinated mutation boundary to hold watcher work until mutation refresh returns.

Final signed-build native acceptance completed checkout in 22.895 seconds under watcher load. Its mutation refresh completed in 10.414 seconds. Three native Cancel actions cleared pending state after 75 ms, 8.467 seconds and 7.295 seconds. These clicks occurred after the branch mutation had applied, so Activity correctly reported success. Early native cancellation was not reached; automated tests cover cancelled and uncertain outcomes. The final run contained zero lease-busy errors. Sol independently approved the boundary and reviewed the native evidence.

Independent SSH confirmed clean `p3` at the expected hash. Final cleanup restored clean `main` through SSH because native branch-picker input was unreliable on this run. All validation managed sessions are closed. The extra validation tab was removed using the exact Debug local-control endpoint, followed by native verification of the original single Tab 1.

Two nonmutation watcher refresh failures remain in the evidence: a transient `git_branch_parse_failed` during checkout and `git_execution_unavailable` at pane closure. Subsequent mutation refreshes succeeded. These observations limit broader parity sign-off; they do not reproduce the checkout lease storm or drain hang.

## Verification evidence

- 176 component tests passed: 49 Git panel, 47 GitHub lifecycle, 60 close policy and 20 picker tests.
- 26 execution runtime tests passed after the watcher-pressure regression. Red reproduced four acquisitions instead of one; green completed checkout refresh before releasing trailing watcher work.
- All 18 managed Git transport tests passed, including cancellation read/mutation distinctions.
- Focused checkout/startup SwiftPM tests and full Go race suite passed.
- Final signed Debug build and deep/strict signature verification passed. Final repository file_length check exited successfully with 67 warnings and zero serious violations across 1685 files.
- Runtime evidence is under `.build/parity-gap-fixes/`; logs are `.build/parity-gaps-*.log` and `.build/ibd16-*.log`.

Native screenshots became blank during later acceptance. Accessibility state and runtime traces remained available. For the final fresh session, the working-directory command used the exact Debug owner terminal API because native keyboard focus was unreliable; panel actions used native accessibility controls. No production app or server was changed.
