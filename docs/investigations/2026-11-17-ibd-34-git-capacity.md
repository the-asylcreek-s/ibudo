# IBD-34 Git failures

Task: https://kaneo.asylcreek.xyz/asylcreek/task/IBD-34/more-git-failures-have-been-happening-on-prod-since-the-move

## Confirmed observations

Read production `~/Library/Logs/Ibudo/runtime.trace.ndjson*`,
`~/Library/Application Support/Ibudo/server/services.trace.ndjson`, and
`activity_events` through a read-only SQLite connection. No production state was reset.

- At 2026-11-16 22:39–22:40 UTC the server rejected 140 local
  `git.command.start` calls as `busy`.
- At 2026-11-17 10:51 UTC it rejected 55 `ssh.git.command.start` calls as
  `busy`. Client diff failures and automatic refresh failures appear in Activity
  at the same time. Rejected starts are followed by unsuccessful status/cancel
  requests, which the client reports as unavailable Git operations.
- Remote response counts per minute at 10:46 through 10:51 UTC were
  618, 949, 767, 777, 728, and 711. This makes the five-minute receipt limit
  relevant to normal production traffic. Traces do not record which admission
  limit caused each individual `busy` response.

## Reproduced defect and fix

The owner retained acknowledged receipts for five minutes for replay protection,
then counted them against a 4,096-job admission limit. A deterministic test
reproduced rejection of command 4,097 even though every earlier command had
completed and been acknowledged. This is shared owner capacity, so activity in
one repository can affect another repository using that owner. Both local and
SSH execution use `hostGit`.

The fix limits outstanding commands to 128 without charging acknowledged
receipts against that count. Retained receipts still expire after five minutes,
and still prevent duplicate execution or replacement of an operation ID.
The 256 MiB admission budget now also charges an estimate for retained request,
fingerprint, and receipt overhead, including after output acknowledgement.
Output reservations and abandoned-receipt expiry are preserved.

The regression covers 4,100 acknowledged commands alternating between two
repository roots and two viewers. A second test confirms that 128 unconsumed
receipts still reject further work and that acknowledgement restores capacity.
Existing tests exercise actual local Git, SSH helpers, receipt recovery, output
expiry, and leases.

## Separate branch-read issue

Production traces also contain `git_branch_parse_failed`, including a sidebar
failure for `/Users/asyl/Documents/cliproxy-api`. Current read-only inspection of
that local repository finds configured remote `origin` and a remaining
`refs/remotes/upstream/main`. The branch parser explicitly rejects unresolved
remote identities, as its existing test requires. This repository state can
produce that diagnostic independently of server capacity. The traces do not
retain the parse failure message, so it is not established as the explanation
for every branch failure.

A disposable real-Git fixture now reproduces this condition by removing only
`remote.upstream` configuration while retaining `refs/remotes/upstream/main`.
Before the fix, refresh reports `git_branch_parse_failed` and loses the current
branch and branch list. The parser now omits remote-tracking refs that match no
configured remote. Local branches and configured remotes stay available, without
inventing remote authority or deleting refs. Ambiguous configured remote
identities and malformed records still fail validation. The real-Git regression
confirms that branch/working-tree refresh succeeds and the orphaned ref remains.
No production refs or remote configuration were changed.

## Definite admission rejection versus uncertain dispatch

`ServerGitService.command` previously queried a receipt after any failed start,
including a definite `busy` response. Because the owner had rejected admission,
there was no receipt. The subsequent missing-receipt error marked the operation
uncertain and lost its workflow scope. This matches the start/status/cancel
sequence in the production trace.

A regression reproduces the error using a rejected mutation followed by another
command in the same workflow. Before the fix it incorrectly marks the rejection
uncertain and blocks the following command. The client now treats an explicit
`busy` start rejection as undispatched. It does not query or cancel a nonexistent
receipt, does not invalidate the workflow, and does not retry the rejected
command. Lost transport replies still query their exact receipt and preserve
mutation uncertainty when the outcome cannot be established.

## Deployment boundary

The server binary is built in `.build/terminal-server`. Production has not been
replaced or restarted. Live sidebar acceptance after installing the fixed build
remains unverified, and IBD-34 must not be marked complete on this evidence alone.

## Verification

- Before the fix, the new capacity regression failed at command index 4096 with
  `busy`.
- `./scripts/build-terminal-server.sh go test -race -count=1 ./...` passed,
  87.074 seconds.
- `./scripts/build-terminal-server.sh go vet ./...` passed.
- `./scripts/build-terminal-server.sh` and its `--check` verification passed.
- `git diff --check` passed. No Swift files changed.

## Follow-up verification

- First fix committed as `455e29ac` on `fix/ibd-34-git-stability`, based on
  freshly fetched `origin/main` at `aaf00660`.
- Capacity regressions passed again after switching branches, with the race
  detector enabled.
- The orphaned-ref regression failed with `git_branch_parse_failed` before the
  parser fix, then passed against a real disposable repository.
- The rejected-start regression failed with five assertions before the client
  fix, then passed.
- Focused verification passed 33 local/SSH server transport tests and 44 branch
  parser/refresh tests. Lost-reply and uncertain-mutation tests still pass.
- Repository-wide `swiftlint lint --no-cache --only-rule file_length` passed,
  with 67 warnings and zero serious violations across 1,690 files.
- Additional `swift test --filter 'GitBranchMutationServiceSwiftPMTests|GitRemoteSync'`
  verification passed, covering branch mutations and remote-sync authority,
  lifecycle, reconciliation, and actions.
- `git merge-base --is-ancestor origin/main HEAD` confirms the first fix includes
  the fetched main branch. Follow-up changes are separate from the first fix.

## GraphQL read classification and retained failure details

Further trace review found three SSH owner events at 2026-11-17 10:32:52,
10:32:57, and 10:33:53 UTC labeled `git_failed`, with exit code zero and
`did_start=false`. Their retained fields cannot distinguish a GitHub failure
from a Git result code. The original causes remain unproven.

A separate executable probe reproduced classification of `github.http` requests
with `httpMethod=POST` and `semantics=read` as mutations. Ibudo uses this shape
for read-only GraphQL queries. The owner now respects read semantics rather than
using the HTTP verb alone to require a mutation lease or produce mutation
Activity events. Requests marked as mutations retain their lease requirement.

Owner result events now carry `git_method`, `git_code`, `github_failure`,
`github_outcome`, and `http_status` into both Activity metadata and server traces.
String values use explicit enum allowlists. Unknown nonempty strings become
`other`; empty values are omitted. Raw errors, arguments, request bodies,
credentials, paths, and helper output are not added to diagnostics. Existing
`unconfirmed` handling remains intact for potentially dispatched mutations.

The new regressions first failed because GraphQL reads required a lease and
both sinks lacked result details. They now verify read admission without a
lease, absence of mutation events for successful/failed reads, continued lease
enforcement for mutations, retained Git/GitHub result details in both sinks,
and redaction of unknown helper-supplied strings.

Final verification for the combined branch passed the full terminal-server
suite with the race detector, `go vet`, the server build/freshness check, 201
focused Swift tests, repository-wide SwiftLint file-length validation, and
`git diff --check`. A read-only independent review found no blocking findings.
Production installation and live acceptance remain outside this change.
