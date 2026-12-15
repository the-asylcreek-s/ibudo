# IBD-717 (E3): watch SSH git and the SSH Files tree on the helper

Goal: an SSH repository refreshes from a watch on the remote instead of a fixed 5 s poll, and the SSH Files
tree follows remote changes without user input, the way local and forwarded ones do. Builds on E2 (IBD-712):
the helper's filesystem channel, `remotefs.Service`, its watch budget and notifiers.

## What E2's index watch cannot give

The index watch is scoped to what search lists: it skips hidden, ignored and noise directories and never
watches `.git`. Git needs `.git` (HEAD, index, refs, packed-refs, config, stash logs) and hidden working-tree
paths; the tree shows hidden files. So `fs.watch` does **not** reuse an index watch. It has its own watcher per
root, sharing E2's pieces: the inotify reader (through a sink interface), the FSEvents stream, the `watchBudget`
of the `Service`, the LRU/TTL/Close lifetime rules and the degrade vocabulary. (Deviation from the brief's
"reuse the index watch if held": it is not the same set of directories.)

## Helper: `fs.watch {root, after, view}`

A long poll on the filesystem channel, waiting at most 20 s. `view` is `tree` or `paths`.

- `after == 0`: baseline. Starts (or finds) the root's watcher and answers its cursor at once, `changed:false`.
- `after != 0`: answers when something changed, or empty at 20 s.
- A cursor that is not the current watcher's (evicted, degraded, helper restart) answers
  `{after:0, changed:true, rescan:true}`: the client refreshes everything, and its next poll with `after:0` is a
  fresh baseline. That is the only reset path; there is no mid-life restart.
- Cannot watch (budget or `EMFILE`/`ENOSPC`, no watcher on this platform, root unreadable, root gone):
  baseline answers `{watching:false}`. A watcher that degrades later (overflow, root removed) closes, is evicted,
  and the pollers get `rescan:true` with `after:0`; the next baseline either watches again or says `watching:false`.
- Reply: `{after, changed, watching, rescan?}` plus
  - `view:"tree"`: `directories` (relative to root, `"."` is the root) and `invalidatedDirectories`, derived from the changes
    the way `files.watch` derives them (parent of every changed entry; a created/removed/renamed directory is
    also reloaded and its contents are stale; at most 64 directories, else `rescan`).
  - `view:"paths"`: `paths`, the distinct changed paths relative to root (`""` is the root), at most 4096, else `rescan`.
- Cursor: `epoch<<40 | position` in a per-watcher change log, 4096 entries / 512 KiB. A reader behind the log gets `rescan`.
- Request decoding is strict like the index methods; `root` must be a directory, not `/`.

### Watcher

`changeLog` (platform neutral): ring of `{path, kind}` (kind: file change, directory entry change, directory
metadata change), position, failure, a broadcast wake.

- **Linux.** The E2 `inotifier` reports through a `notifySink` (the `batcher` already is one), in a raw mode: every
  name event is reported as its path (file create/delete/move/`CLOSE_WRITE`/`ATTRIB`; directory create/delete/move
  as a directory entry change), without E2's `.git`/`.gitignore` rewriting. The sink walks a created or moved
  directory (watch before list, so nothing between is missed) and logs what it finds. The first walk watches the
  whole root except: noise directories (`LocalNoiseName` other than `.git`) and `.git/objects`, `.git/lfs`. That is the
  trade for the budget: a change under `node_modules`, `target`, `build`, `dist`, `vendor` or in git objects does not reach the log.
  Symlinks are not followed.
- **macOS.** One FSEvents stream per root (`fsevents.StartStream`), followed with `Follow(position)`; each event
  becomes a log entry from its flags (created/removed/renamed + dir flag, modified, inode meta); poison flags, an
  overflowed stream or a changed root fail the watcher. Paths under `.git/objects`/`.git/lfs` are dropped.
- **Other platforms / no cgo.** No watcher: `watching:false`.

### Service

`Service` holds the watchers in a map next to the index entries: LRU past 8 roots, 60 s idle TTL (a long poll in
flight is use), a per-watcher ticker goroutine sweeps idle ones, `Close`/eviction stops the notifier and gives the
budget back. The budget is the same `watchBudget` as the index's, so both together stay within
`min(8192, max_user_watches/2)`.

## Owner (TerminalServer)

- `ssh.files.watch {connectionID, generation, sessionID, root, after}`: a direct host method next to
  `ssh.files.index.*`; relays `fs.watch` with `view:"tree"` through the same generation/session checks
  (`sshFilesChannel`, moved onto `server` so the git service can use it). Reply is `files.watch`'s shape
  (`after, changed, directories, invalidatedDirectories`) plus `watching`.
- `ssh.git.watch {connectionID, generation, sessionID, operation:{repository, root, after, scope}}`: goes through
  `executeSSHGit` into the remote `git.Service.watch`. For a remote service the layout comes from
  `git rev-parse --path-format=absolute --absolute-git-dir --git-common-dir` on the helper (no local fs), the roots are
  the same (worktree, plus git dir and common dir when outside it), the waiter is the helper's `fs.watch` in `paths`
  view, and the existing classifier turns paths into roles. Reply is `git.watch`'s, plus `watching:false` when the
  helper cannot watch (never set by the local service).
- Both are advertised in `server.info` methods, allowlisted in trace with cancelled polls not traced, and added to
  the forwarded viewer's method sets.
- Poll bound: the helper waits 20 s; the Swift side asks with `UnixServerServiceTransport.maxTimeout` (30 s).

## Swift

- **Git.** `ServerGitService.watch` goes through `execute`, so an SSH-bound service sends `ssh.git.watch`. The SSH
  transport (`ServerSSHGitTransport`) offers `startWatching`; the execution runtime finds the source for a repository
  (its focused/captured bundle's pane) and the composition's `startWatching` uses it for `.ssh` endpoints.
  Same signals (`ServerGitService.signals`) and the same 250 ms pacing: `startWatching` is the one local uses.
  `watching:false` or an owner without the method ends the start as `.failed("ssh_git_watch_unsupported")`.
- **Coordinator.** `installWatchIfNeeded` no longer special-cases SSH into the poll. SSH installs the watch like
  local. The 5 s poll is the fallback: after an unsupported start, an unsupported reply, or three consecutive failed
  starts/deaths, the repository runs the poll loop (what is there today) until its demand goes away.
  The scope stays `.all` only (SSH has no metadata-only watch today), so a repository nothing displays still has
  neither watch nor poll.
- **Files tree.** `SSHFileWatchRequest`/response contracts; `ServerSSHService.watchRequest` sends `ssh.files.watch`
  with the 30 s timeout; the registry's `readRemoteWatch` runs it through the same authorisation as `readRemoteIndex`.
  `SSHFilesWatchSource` (a `LocalFileWatchSource`, the same loop as `ServerFilesWatchSource` including pacing) feeds
  `FileWatchRefreshCoordinator`, which now also watches a remote tree root; `FileTreeRuntimeModel.refreshForFileWatch`
  and `invalidateDirectoryListings` already work through the remote loader. A watch that is unsupported or ends
  with `watching:false` stops quietly: the tree stays manual.
- `GitRepositoryStatusRuntime` is **not** changed. Its 5 s poll refreshes the picker's sibling repositories (local ones
  too) through `.discovery`; the focused repository's refresh already comes from the coordinator. A watch per sibling
  would spend a watcher budget on repositories nobody displays.

## Tests

- Go helper: `changeLog` (cursor, eviction, rescan, wake); service with a fake watcher (baseline, change, empty at the
  wait, rescan for a foreign epoch, `watching:false`, LRU, TTL, Close, cancel, two readers); real watchers: Linux in
  a container (create/modify/remove file and dir, nested new dir, `.git` paths, noise dir skipped, budget cap,
  overflow, root removed, drained setup event), darwin natively.
- TerminalServer: `ssh.files.watch` and `ssh.git.watch` through the real helper (a change arrives, a stale session,
  invalid fields, `watching:false` fake); remote `watchLayout`; method lists; trace.
- Swift (SwiftPM): requested timeouts recorded (`<= maxTimeout`, and `> 20 s` helper wait), contracts, the tree watch
  source (pacing, `after` handling, `watching:false`), git signals. Unit/component: the coordinator's SSH path
  (watch drives refresh, fallback to poll), and the **UI hook**: a followed change reloads the visible tree rows.

## Not doing

- No metadata-only SSH git watch, no preview watch for SSH files.
- No gitignore awareness in `fs.watch` (noise directory names only).
- No per-root budgets.
