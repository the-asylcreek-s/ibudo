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

No refs or remote configuration were changed. Resolve the intended ownership of
that upstream ref before removing it or restoring its remote. No speculative
branch-parser change is included.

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
