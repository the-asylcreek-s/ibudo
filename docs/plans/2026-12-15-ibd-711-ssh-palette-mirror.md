# IBD-711 (E1): SSH palette search ranks from the client mirror

## Goal

SSH palette file search ranks from a client-side `FileSearchMirror`, the one local and forwarded
workspaces use, fed by the helper's portable `remotefs.Index`. Warm typing sends no remote RPC per
keystroke. One refresh runs when a palette session opens.

Today each keystroke sends `ssh.files.request` with an `fs.search` payload: one remote BFS (500 ms,
20k entries, 200 matches) through the 8-slot, non-cancellable `ssh.exchange.*` queue.
Watching over SSH is E2 and out of scope: the index is refreshed by an explicit rescan.

## Wire

### Helper filesystem channel (strict JSON, `method` plus fields)

| Method | Request | Reply |
| --- | --- | --- |
| `fs.index.open` | `{method, root}` | `{generation, cursor, token, pages, total, limited[], skipped, depth, elapsed}` |
| `fs.index.page` | `{method, root, token, page}` | `[{p,k,s,m}, ...]` (relative path, kind, size, mtime seconds) |
| `fs.index.refresh` | `{method, root, generation, cursor}` | `{generation, cursor, reset, upserts[], removes[], limited[]}` |

The shapes are D1's (`files.index.open`, `files.page`, `files.index.changes`), minus `watching`.

- `remotefs.Service` (new, per helper process) owns an LRU of `Index` per canonical root: 4 roots,
  3 min idle TTL, expired and over-cap entries dropped lazily on each call (no timers). It replaces
  `remotefs.ExecuteContext` as the channel's executor and forwards every other method to it.
- `open`: `/` is `too_broad`. `$HOME` is kept like any root but is never watched (E4): a watch would spend the Linux
  inotify budget, and `~/Library` on macOS changes all the time. It is indexed on request, so open reports
  `watching:false` and a reopen runs `Rebuild`, as for any unwatchable root. Get-or-create the entry;
  a new entry runs `Build`, an existing one runs `Rebuild` (nothing watches, so a reopen must not
  serve an old snapshot). Concurrent opens of one root wait on the entry's `ready` channel. The snapshot is cut into pages of at most 2048
  records and 256 KB (split in halves like `files.StorePages`), held by token for 1 minute, at most 4
  sets, released with the last page. Caps are `DefaultIndexLimits` (50k records, depth 32, 5 s).
- `refresh`: unknown root or generation, or cursor the ring cannot continue, replies `reset` without
  scanning. Otherwise `Rebuild`, then `Since(cursor)`. A delta over 256 KB encoded replies `reset`.
- `fs.search` is deleted from the helper (`search.go`, its tests, `remoteSearchLimits`, the
  `query` request field). `matchesSearchName` goes with it if nothing else uses it.

### Owner TerminalServer (direct host methods, not `ssh.exchange.*`)

`ssh.files.index.open`, `ssh.files.index.page`, `ssh.files.index.refresh`.
Payload: `{connectionID, generation, sessionID, root, token?, page?, indexGeneration?, cursor?}`.
`generation` is the connection generation, as in `ssh.files.request`. The owner builds the helper
payload from the fields (the client never sends raw helper JSON), checks connection generation,
session id and helper readiness exactly like `executeSSHFiles` (the shared part is extracted),
sends it on the filesystem channel and returns the helper's reply payload. A helper error frame
becomes the method's error code. Registered in `host_services.go` (switch plus the advertised
`Methods`) and the trace allowlist. Because `server.info` advertises them, a viewer of a forwarded
workspace calls them through the owner like `ssh.upload.*`.

## Swift

- **IbudoCore** `SSHFileIndexContracts.swift`: `SSHFileIndexRequest` (`open/page/refresh`) and
  `SSHFileIndexResponse` (`opened/page/refreshed`) plus the Decodable wire records.
- **IbudoServices** `ServerSSHService.indexRequest(...)` maps a request to the three methods
  through `client.execute` (owner check and error mapping as `filesRequest`).
- **IbudoTerminalRuntime** registry: `bindManagedSSHIndexRequest`, `readRemoteIndex(target:root:request:authorization)`.
  It reuses the existing target validation (`validateRemoteFiles`, before and after the call), so
  the same focus/session/generation rules that guarded `fs.search` guard the index calls. The
  validation core of `readRemoteFiles` is extracted and shared; the new path does not record
  `terminal.ssh.remote_files_operation` per call.
- **IbudoServices** `SSHFileSearchIndexHost` (`FileSearchIndexHost`, `@MainActor`; wire records convert off main): one remote root
  per host. `reportsChanges` is false, so `FileSearchRootIndex` gives the rules unchanged: first
  request builds (`open`: snapshot pages into `mirror.replace`), a new palette session
  refreshes (`rebuildStale`: `refresh` into `mirror.apply(delta:)`, or `open` on reset or error),
  a failed index rebuilds. The transport is a closure set per call, because each call needs the
  current focus authorization. `SSHFileSearchIndexStore` keeps hosts keyed by
  `(connectionID, generation, sessionID, root)`, at most 4. A new connection generation or session id
  is a new key, so the stale host is dropped, never reused.
- **App** `SSHPaletteFileSource.search` asks the store's host for the index (waiting only while the
  mirror is empty), queries the mirror with the local evaluator (`FileSearchPolicy`, files only),
  and turns the records into the existing SSH rows (preview, nvim actions, `RootSearchFuzzy`
  scoring). Both paths use it: the owner (`searchSSHFiles` in `SSHPaletteFileSource`, store on
  `ControllerBuilder`) and the viewer (`ForwardedFilesRuntime.searchSSHFiles`, store on the runtime,
  cleared in `invalidate`). The index is requested when the palette opens, even before a query is
  typed, so the first keystroke finds it warm. The viewer needs the three methods advertised
  (`ForwardedFilesRuntime.sshSearchMethods`); an owner without them shows the existing
  "File search is unavailable" note.
- **Deleted**: `SSHRemoteFilesRequest.Method.search`, `SSHRemoteFilesResponse.search`,
  `maximumSearchResults/QueryBytes`, `SSHPaletteFileSource.search`'s read-closure BFS path, and the
  `fs.search` fixtures. `ServerServiceDiagnostics` lists the new methods.

## Tests

- Go helper: `Service` open/page/refresh against a temp root (delta after create/remove, reset on
  unknown generation, `/` and home guards, LRU/TTL by a per-instance clock, concurrent open, page
  size bound, strict decoding). Existing `fs.search` tests go.
- Go owner: the three methods against a fake helper channel: stale generation/session,
  helper_unavailable, error-frame mapping, payload shape.
- SwiftPM: wire decoding, `SSHFileSearchIndexHost` with a fake transport (open then refresh with
  one RPC, reset falls back to open, new session id refreshes once, typing sends none), registry
  validation (stale focus refused), store keying.
- Xcode: the SSH palette ownership tests keep their intent (SSH never calls `files.index.open` on the
  owner) and assert helper `fs.index.*` instead of per-keystroke `fs.search`: one open, zero
  requests for further keystrokes, one refresh per new palette session, owner and viewer.

## Verification

`just remote-helper-test`, `just remote-helper-lint`, `just terminal-server-test`,
`just swiftpm-test`, locked `unit-test` and `component-test`, `swiftlint file_length`,
`just remote-helper-sync` (then `cmp`).
