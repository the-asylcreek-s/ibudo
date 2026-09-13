# Ibudo file-preview.06 completion evidence

Date: 2026-09-13

Task: `file-preview.06` Remote File Tree And Preview

Status: Complete after reproducing and fixing the user-reported folder-focus
failure. Final automated and live verification passed.

## Implemented contract

Files uses authenticated remote filesystem RPC for SSH contexts, retaining the
existing Neovim, tmux, then trusted shell precedence. Remote previews persist their
source pane, SSH launch identity, root, and path as a typed remote location. Legacy
local locations remain decodable.

Selecting a captured remote preview resolves Files through that preview's source
SSH pane, including after another terminal was selected. Directory reads reuse its
captured authorization. Focus changes do not transfer ownership to a different SSH
pane. Pending operations still reject focus changes and source invalidation across
an await, including changes away and back.

Connection, helper, launch, root, and tool changes invalidate captured content.
Unchanged tool heartbeats preserve semantic identity while independent publication
revisions reject replayed updates. Closed previews release their captured readers;
opening the same location later can capture a fresh source.

Restore persists no live tool registrations or read authority. Recovery requires
fresh trusted shell context at the captured root. Missing source/profile or unavailable
credentials leave a recoverable unavailable view. Refresh cannot silently adopt a
new tool or different location.

Remote text reads are capped at 65,536 bytes and 20,000 displayed lines. Loading,
missing/unreadable, transport error, unavailable, oversized, and binary metadata
states are explicit. Remote previews do not render local Markdown resources or
expose local openers, file watching, search indexing, or composer selections.
Remote tree row actions carry an opaque root identifier so stale actions cannot
reach a newly selected local tree with the same path.

## Automated verification

- 167 component tests passed: tree presentation (37), remote preview (11), remote
  tree (6), preview bootstrap (32), and tree bootstrap (81).
- The 17 remote component tests passed again after narrowing a closure capture.
- After reproducing the restore race with a failing regression, 50 affected tests
  passed: remote preview (12), remote tree (6), and preview bootstrap (32).
  Reconciliation preserves an uncaptured recovery load while still rejecting a
  known stale binding and its late result.
- 16 SSH Files authorization and remote tool registry tests passed, including
  delayed invalidation, focus/source changes away and back, and unchanged heartbeats.
- 5 remote location contract tests passed, covering persistence and typed identity.
- Component tests use shared DerivedData, serial execution, and disabled coverage.
  SwiftPM checks use `--no-parallel --disable-code-coverage`.
- Repository file-length lint passed with warnings and no errors.
- Independent spec and correctness review found no remaining shipping blockers.

## Live verification

`just build-debug-app` succeeded. In the rebuilt IbudoDebug app, an existing saved
SSH profile provided authenticated remote shell context. Verified:

- Remote directory listing and read-only text preview through Files.
- Remote row menu contains Open Preview, Copy Path, Copy Relative Path, and Refresh.
- Selecting the preview keeps its source tree visible; expanding a remote directory
  returns child rows while the preview stays selected.
- Switching to a local terminal and back restores the preview's original SSH root.
- Refreshing a fresh preview retains its content and source tree.
- Relaunching restores an unavailable preview without old read authority. Selecting
  the reconnected source and refreshing the saved preview recovers its content.
  Directory expansion works while that recovered preview remains selected.
- Changing the source shell root invalidates the old preview without retargeting
  its captured path (checked before the final restore-race fix).

The live check exercised trusted shell context, not a new manual Neovim/tmux session
or missing-credential scenario. Those boundaries are covered by automated tests.
The existing profile and final preview remain open for user inspection.

Files operation traces recorded successful list/read operations with only bounded
method, result, duration, count, and byte attributes. The inspected sample contained
no remote paths or source identities. Evidence is in the Debug runtime NDJSON log;
a filtered local copy is `.build/file-preview-06-live-files.ndjson`.
Repository file-length lint and whitespace checks passed on the final source.

No helper artifacts, SSH profiles, credentials, or remote files were modified.
Remote writes, remote watching/indexing, remote Neovim routing, and remote composer
chips remain outside this task.

## User-reported first-connection follow-up

A subsequent live SSH pane showed a connected shell but unavailable Files after
first-time host-key acceptance. Its helper probe failed before handshake. Invoking
the existing Retry Remote Helper action succeeded: probe, both transports, and
authenticated ready state were recorded at 19:39:14–16 UTC. This supports a startup
ordering explanation, but the bounded failure code does not identify the precise
OpenSSH failure. Files recovery was not verified: the pane closed during the UI
check before a fresh trusted cwd was observed. No production code changed for this
follow-up. The existing unavailable message does not explain the helper retry step.

## Recovery fix and verification

Files now offers **Retry remote file access** when the existing SSH retry command
is available. The presentation queries actual dispatcher availability; dispatch
revalidates the current SSH owner. The button disappears while retry is underway.
Without trusted cwd, the message explains connecting the source SSH pane and
pressing Return there to report its current folder. Local search is hidden while
remote Files is unavailable. No authentication or helper transport policy changed.

Final focused verification passed 44 tests: 38 Files presentation tests and six SSH
cwd runtime integration tests. The runtime tests check retry availability through
ready, degraded, retrying, and recovered states. Existing outdated assertions were
corrected to distinguish retained requested paths from absent trusted cwd; they
also assert requested trust and lack of remote capabilities. Debug build, repository
file-length lint, and whitespace checks passed. Independent review found no blockers.

In the rebuilt app, connected the same saved profile used in the report and verified
its tree. Terminated only its identified app-owned filesystem-helper SSH subprocess
to induce degraded access. Files displayed the new button. Clicking it restarted
the helper; pressing Return in the unchanged SSH shell restored trusted cwd and
164 directory entries. Opening a file then rendered its read-only preview.

The bounded recovery evidence records failure, retry, ready, cwd acceptance, list,
and read events in `.build/file-preview-06-recovery-evidence.ndjson` (59 records).
It excludes pane, destination, path, credential, and helper identities. Recovery
read returned 3,573 bytes in 9 ms. The first-time host-key prompt was not recreated
by deleting trust data; its exact original probe failure remains unclassified.
The verified fix makes this recoverable state actionable from Files.

## Subsequent folder-expansion failure

At 20:59:43 local time, helper readiness and trusted shell cwd succeeded; the root
list returned 164 entries. Folder reads at 20:59:50, :52, :54, and :57 each returned
stale_context in 0 ms. Empty remote-tool heartbeat expiry followed at :58, after
the failures had already started. No helper failure or cwd-clear event preceded
them. The current validation trace does not distinguish which stale guard failed.
A selected SSH pane losing actual terminal responder focus is the leading
hypothesis: the adapter clears registry focus without a trace, and normal Files
reads require that focus even when the selected source pane is unchanged. This
explanation is not yet verified in the affected session. Preserved bounded events:
`.build/file-preview-06-folder-failure.ndjson`. No runtime state or production code
was changed during this trace inspection.

## Selected SSH source versus native keyboard focus

Live reproduction confirmed the folder-expansion cause. Clicking the SSH terminal
body, without pressing Return or reconnecting, restored the root listing. Clicking
the folder text then produced an immediate stale-context rejection. Earlier live
checks had used disclosure buttons or a focused preview, missing this row-focus path.

Files now uses a separate selected-source authorization route. The app pins the
selected SSH pane, workspace/tab owner, launch, and selection revision; the registry
retains process, connection, helper, root, and tool validation before and after each
read. Native responder changes do not revoke this authorization. Existing strict
registry callers retain their original focus checks.

A failing regression reproduced responder-blur rejection before the fix. The final
SwiftPM selection passed 19 tests across two suites, including native blur before
and during reads, unselected-source rejection, and late identity/selection changes.
62 component tests passed: remote tree six, remote preview 12, Files presentation
38, and SSH cwd runtime six. File-length lint and review passed.

An empty tool-provider session also made a shell target appear to change at
heartbeat expiry, resetting expansion. The canonical target now carries a tool
session only when a tool is selected. Eight resolver tests passed, including shell
target equality across empty-provider expiry/removal and retained selected-tool
identity; the 18 remote component tests passed again.

Final rebuilt-app verification used folder **text rows**, not only disclosure
buttons. The parent folder opened and remained expanded through the recorded empty
tool heartbeat expiry at 20:14:24 UTC. A nested folder read succeeded afterward.
After a further 20-second wait, expansion remained unchanged. Refresh while Files
held keyboard focus returned the root and both expanded directories successfully;
opening a nested text file rendered its preview. The final trace sample contains
seven successful list/read operations and no stale-context results. Read returned
1,346 bytes in 6 ms. No connection settings or remote files were changed.

Before/after evidence is retained in
`.build/file-preview-06-selection-focus-before.ndjson` and
`.build/file-preview-06-selection-focus-after.ndjson`. The latter includes bounded
tool expiry events and successful Files operations, without paths or remote
identities. The rebuilt app remains open for user verification. No commits made.

## Remote format and size parity

The preceding implementation was checkpointed on
`feat/remote-file-preview-progress` as `a2a9566`. Subsequent format-parity changes
remain uncommitted.

The original remote path treated a 64 KiB RPC chunk as the whole preview limit and
accepted only text. Remote previews now share local format classification and
limits: 32 MiB images, 2 MiB / 20,000-line truncated text, and native Quick Look
formats without an additional app size cap. PDF, Office/iWork documents, RTF, and
supported movies use the existing native renderer. Unsupported formats remain
unsupported on both paths; certificate files are outside the local whitelist.

Raw-byte reads retain the 64 KiB per-request bound. Continuations require a file
revision; the helper rejects changed files, including same-size writes with restored
mtime. A preview load pins one selection revision across all chunks and checks
request freshness. Downloaded native/image files use private temporary resources
whose leases survive native-host references and remove partial or released files.
The persisted identity and displayed basename remain those of the remote file.

Automated verification: 10 Swift protocol tests, 35 component tests, and 40 hosted
preview tests passed. All seven Go packages passed race tests; packaged helper
sync/verification passed. File-length lint reported zero serious violations across
1,274 Swift files. Independent review found no remaining blockers.

The final Debug build passed and was restarted with the regenerated helper. In
IbudoDebug, the existing source SSH pane regained a trusted root; refreshing the
user's existing PDF, 2.3 MB JPEG, XLSX, and PPT tabs rendered the PDF page, decoded
image, spreadsheet grid, and presentation slide respectively. No remote files or
connection settings were changed. The app remains open on the presentation.

Live evidence from 20:35:33–20:36:51 UTC is retained in
`.build/remote-preview-parity-live-evidence.ndjson`: one successful directory list
and 66 successful raw reads, totaling 4,226,795 bytes, with a maximum chunk of
65,536 bytes and no error results. The sample contains only event timestamps/names
and bounded operation attributes; no paths, document contents, file revisions,
credentials, or connection identities. No document screenshots were saved as
artifacts. Movie playback and every native whitelist extension were not separately
tested live; they share the existing local renderer route.

Remaining differences: remote Markdown stays in source mode; remote auto-watching,
local Finder/external-editor actions, and composer source-comment actions are not
available. Sibling resources referenced by documents are not downloaded. Remote
symlinks and special files remain refused, and directory-based document packages
are not downloaded. Native previews require a completed transfer and a live source
connection for refresh; the remote file is not a filesystem snapshot.
