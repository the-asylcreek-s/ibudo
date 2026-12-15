# IBD-712 (E2): watch the SSH index so remote changes reach the palette

Goal: while the palette is open over SSH (and ssh-on-forwarded), a file created, removed or renamed on the
remote shows in results within about 1 s, without reopening the palette. Helper CPU, fds and watches stay
bounded. Builds on E1 (`remotefs.Service`, `ssh.files.index.*`) and D1 (`files.index.changes`).

## Helper: watching

No CGO (`CGO_ENABLED=0`, reproducibility `cmp` unchanged). Stdlib `syscall` only.

- **Where.** `internal/remotefs`: `watch.go` (shared: budget, notifier interface, batch coalescing),
  `watch_linux.go` (inotify), `watch_darwin.go` (kqueue), `watch_other.go` (no watcher: `watching:false`).
- **Scope.** The scan tells the watcher about each directory *just before it lists it*
  (`Index.SetDirectoryHook`, called from `scanDirectory`). So only non-ignored, non-hidden, non-noise
  directories the index covers are watched, with the index's own rules. Watch-before-list closes the race: anything
  created after the watch is either in the listing or produces an event. It also covers directories that appear
  later: `Apply` rescans a new directory through the same `scan`, which watches it before listing it.
  A re-scan (`Rebuild`) re-announces directories already watched; that is a no-op.
- **Linux (inotify).** `InotifyInit1(NONBLOCK|CLOEXEC)` wrapped in `os.NewFile` so `Close` unblocks the reader.
  One watch per directory with `CREATE|DELETE|MOVED_FROM|MOVED_TO|DELETE_SELF|MOVE_SELF|ATTRIB|CLOSE_WRITE`
  (`CLOSE_WRITE` only matters for `.gitignore`). `wd -> rel` map; adding a path whose inode is already watched
  returns the same wd, so a renamed directory just gets its path updated when its new location is scanned.
  `MOVE_SELF` removes the watch (the rescan of the new path re-adds it); `DELETE_SELF`/`IGNORED` forget it.
  Name events map to `IndexChanges`: directory create/delete/move => `Rescan(entry)`; file => `Reconcile(entry)`;
  `.gitignore` or `.git` => `Rescan(dir)`; directory `ATTRIB` => `Reread(entry)`.
- **macOS (kqueue).** `Kqueue()`, one `O_EVTONLY` (0x8000) fd per watched directory, `EVFILT_VNODE` with
  `NOTE_WRITE|NOTE_DELETE|NOTE_RENAME|NOTE_EXTEND|NOTE_ATTRIB`, `EV_CLEAR`. A pipe registered with `EVFILT_READ`
  wakes the reader on close. kqueue says *which directory* changed, not which entry, so a changed directory goes in
  `IndexChanges.Relist`: `Apply` lists the directory's names and reconciles the names added or gone against the
  index's children (no subtree read, no stat of unchanged entries). `NOTE_DELETE|NOTE_RENAME` on a directory closes
  its fd (the parent's `NOTE_WRITE` reports the change); on the root it degrades. Known gap, documented: kqueue
  cannot see an in-place `.gitignore` edit; a new palette session's refresh (below) catches it.
- **Coalescing.** The reader batches events for 50 ms, de-duplicated in sets, then calls `Index.Apply` once and the
  index publishes one delta. That keeps a bulk change (git checkout, npm install) to few `Apply` calls.

## Caps and degrade

- **Budget** (`watchBudget`, shared by every root of one `Service`): inotify `min(8192, max_user_watches/2)`;
  kqueue `min(4096, RLIMIT_NOFILE/2)`. Taking a watch past the budget, or `ENOSPC`/`EMFILE`/`ENFILE`, is a cap hit.
- **Queue caps.** Pending changes per batch cap at 8192 paths; the kernel queue overflow (`IN_Q_OVERFLOW`) or our
  own cap is an overflow. The read buffer is 64 KiB, fixed.
- **Degrade triggers:** cap hit, overflow, root deleted/moved/unmounted, a read error.
  - *At open* (cap hit during the first scan): the entry is kept but unwatched, the notifier is closed, `open`
    answers `watching:false`. The client falls back to E1's refresh-on-open.
  - *Later:* the notifier closes and the entry is evicted. A waiting or later `changes` answers `reset`; the client
    opens again, which builds a fresh watched (or, if the cap persists, unwatched) index. No stale watched state survives.
  - Never a crash: every path closes the fds; `Close` is idempotent.
- **No limited reason is added.** `limited` stays `depth|recordCount|elapsedTime` (the Swift decoder knows only
  those); `watching:false` is the degrade signal.
- **Lifetime.** Eviction (LRU past 4 roots, 3-min idle TTL, degrade, `Service.Close` when the channel ends) stops the
  watcher and closes its fds. Idle TTL is swept by the watched entry's own goroutine (a ticker), because lazy expiry
  alone would leave a watcher running for a root nobody asks for. A long poll in flight counts as use.

## Wire

Filesystem channel, helper:

- `fs.index.open` reply gains `"watching": bool`.
- `fs.index.changes {root, generation, cursor}` waits up to 20 s and returns the `fs.index.refresh` reply shape
  (`generation, cursor, reset, upserts, removes, limited`): a delta as soon as one exists, an empty delta at the
  budget, or `reset` (unknown generation, evicted/degraded while waiting, cursor cannot continue, unwatched entry).
  Cancellable like every filesystem request.
- `fs.index.refresh` unchanged (Rebuild + Since).

Owner (TerminalServer): `ssh.files.index.changes {connectionID, generation, sessionID, root, indexGeneration, cursor}`
maps to `fs.index.changes` through the same checks as the other three; the reply is the helper's. Added to
`server.info` methods, the trace allow-lists (a cancelled long poll is not traced), and the viewer's
`sshSearchMethods`. `ssh.files.index.open` passes `watching` through unchanged.

## Swift

- `SSHFileIndexRequest.changes(root:indexGeneration:cursor:)`; `SSHFileIndexOpened.watching` (absent decodes false);
  `ServerSSHService.indexRequest` handles `.changes` (35 s timeout), response `.refreshed`.
- `SSHFileSearchIndexHost`: after `open` with `watching:true` it starts a `FileSearchIndexFeed` on the token, the same
  loop local/forwarded use. `fetch` sends `.changes` through the latest transport; `apply` applies the delta to the
  mirror (revision/status like `refresh`); `reset` stops following and keeps the token, so the next palette session
  refreshes or reopens. `reportsChanges` is true only while the feed is live.
- **Demand.** The feed runs while palette requests keep coming: it stops after 60 s without a `requestIndex`
  (typing sends one per query), and a later request while stopped catches up with a refresh from the held cursor,
  then follows again. Without that the helper would watch a root nobody searches until its TTL.
  A transport failure from a stale authorization (`staleContext`, `cancelled`, `unavailable`) ends the feed as a reset
  rather than retrying a dead authorization.
- `watching:false` => no feed, `reportsChanges` false, E1 behaviour (refresh once per palette session).
- Both palette paths (local-control palette bootstrap and ssh-on-forwarded `ForwardedFilesRuntime`) share
  `SSHFileSearchIndexStore`/`SSHFileSearchIndexHost`, so both get it; the forwarded path additionally needs the owner to
  advertise `ssh.files.index.changes`.

## Tests

- Go, `remotefs`:
  - darwin kqueue watcher on temp dirs: create/remove/rename file and directory, nested new dir (race), ignored dir
    not watched, budget cap -> degrade, root removed -> degrade, Close releases fds (count budget back to 0).
  - platform-neutral service tests with an injected fake notifier: open reports `watching`, `changes` returns a
    delta/reset/empty at the (short) wait, eviction and TTL stop the watcher, cap hit at open keeps an unwatched
    entry, mid-life degrade evicts and resets, long poll cancel.
  - linux inotify watcher tests (same behaviours + `IN_Q_OVERFLOW` mapping + `max_user_watches` budget), built under
    `_linux_test.go`; run in a Linux VM. Locally: `GOOS=linux go vet` and `go test -c`.
  - `Index.Apply` `Relist` test (platform neutral).
- TerminalServer: `ssh.files.index.changes` through the real helper: a created file arrives as a delta; invalid
  fields; stale session.
- Swift (SwiftPM): the host follows deltas while `watching:true`, falls back to refresh when `watching:false`, resets
  on `reset`, stops after idle and catches up on the next request. Contracts test for `watching` and `.changes`.
- Xcode: the SSH palette ownership fixtures' owner answers the new method; `unit-test` and `component-test`.

## Not doing

- No watching of `.git`, hidden or ignored directories (not in the index).
- No inotify `IN_MODIFY` or kqueue file fds: size/mtime of an edited file are not refreshed until the next rebuild; search
  ranks on paths.
- No per-root budgets or tunables beyond the shared one.
