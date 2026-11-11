# libghostty-vt 1.0 and Ibudo's detached terminal server

Date: 2026-11-11. The initial research below inspected Ibudo `e94cbc987134a88ac1e1d759400e8d4cc956ed8a` and pins upstream evidence to the release commit. The implementation update records subsequent authorized changes and verification.

## Finding

The claim is correct when phrased as **libghostty-vt 1.0.0 was released on November 6, 2026**. This establishes a stable C ABI for the headless terminal library. It does not establish a stable public API for embedding the Ghostty application, its Metal renderer, or Ibudo's patched GhosttyKit. [Announcement][announcement], [tag][tag], [C header][vt-header], [internal embedding header][internal-header].

For Ibudo, this is a credible migration target for the server-owned emulator. The useful additions include official binary snapshots with parser continuation, public state and render access, mode-aware input encoding, and broader callbacks. Keep the existing detached Go PTY architecture and native renderer. Evaluate a server-library migration separately from any change to the reconnect format or full-app embedding.

## Exact release and confidence

| Evidence | Verified value |
| --- | --- |
| Maintainer announcement | Mitchell Hashimoto, “Libghostty 1.0,” dated November 6, 2026; opens with “libghostty-vt 1.0 is here.” |
| Release tag | `vt-1.0.0`, independent of Ghostty application tags such as `v1.0.0` and `v1.4.0`. |
| Release commit | `0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec`, committed November 6, 2026 at `22:28:06 UTC`. |
| Annotated tag object | `6b38d55f04e66ebecc472d8be19946edcc6d2e9d`, tagged by Mitchell Hashimoto at `22:55:16 UTC` that day. GitHub reports its signature verified. |
| Header version | `GHOSTTY_VT_VERSION_MAJOR/MINOR/PATCH = 1/0/0`, `GHOSTTY_VT_VERSION = "1.0.0"`. |
| Release preparation | Commit message explicitly says 0.1.0 was skipped and never released. |
| Packaging | Independent `vt-X.Y.Z` release cycle, source/dependency tarballs, shared/static libraries, pkg-config and CMake support. The tagged packaging guide requires Zig 0.17.x, minimum 0.17.0. |

Sources: [announcement][announcement], [tag metadata][tag], [commit metadata][commit-api], [version header][version], [packaging guide][packaging]. These agree on the version and date; there is no unresolved version ambiguity. The tag time is not asserted to be the exact download-publication time. The GitHub Releases API returned only the rolling `tip` release, so a missing conventional GitHub Release entry is not evidence that the independent library release does not exist. Signed download locations are documented by the packaging guide; artifact downloads and signatures were not independently tested. [Releases API][releases].

The official [documentation homepage][docs] identifies itself as 1.0.0. Its linked `stability.html`, `conventions.html`, and `first-terminal.html` returned HTTP 404 during this research. The corresponding official Markdown documentation and public headers were read at the release commit instead. Do not substitute current `main` or old pre-1.0 articles for this release's contract.

## What is and is not stable

The [stability policy][stability] promises that a program built against one 1.x C ABI keeps working with later 1.x releases. Minor releases may add functions, types, enum values and trailing fields in sized structs; existing definitions cannot be removed, resized, reordered or retyped. This is a forward compatibility promise for old consumers on newer libraries. New APIs may be unavailable on an older library. Check both header and runtime versions with the version macros, `ghostty_version()` and `ghostty_build_info()`. Optional features also require capability checks. [Version header][version], [feature policy][features].

Three separate boundaries remain:

- The public Zig module still warns that its API may change without warning. The C ABI promise does not stabilize direct Zig imports. [Zig module][zig-api].
- The binary snapshot format is separately versioned. Format version 1 is explicitly a work in progress with no binary-compatibility guarantee; its bytes may change in any library release. Snapshot function ABI stability does not make stored snapshots or a mixed-version network protocol stable. [Snapshot guide][snapshots], [stability policy][stability].
- `include/ghostty.h` calls itself `libghostty-internal`, tailored to Ghostty's macOS application, not designed for external use, with some Metal-specific functions. Ibudo's full application embedding and patches remain a separate maintenance commitment. [Internal embedding header][internal-header].

The library supplies terminal emulation, not PTY creation, child-process supervision, sockets, reconnect ordering, authorization, native windows, font shaping or a ready-made GPU renderer. Its effects guide expressly says the window, clipboard and PTY belong to the caller; render APIs give the caller data to draw. [Effects guide][effects], [rendering guide][rendering].

## Capabilities relevant to Ibudo

| Need | Released capability | Consequence for Ibudo |
| --- | --- | --- |
| Emulator survives GUI detach | `ghostty_terminal_new`, `ghostty_terminal_vt_write`, resize, configurable scrollback and terminal-owned primary/alternate screens. No library-created threads. | Fits one server-owned terminal per PTY. Go still owns process lifetime, PTY reads/writes, synchronization and attachment identity. |
| ANSI reconnect output | Formatter emits plain text, VT or HTML. VT extras include palette, modes, scrolling region, tab stops, PWD, keyboard modes, cursor position, current SGR/hyperlink, protection, Kitty keyboard flags and charsets. | Useful for the existing byte-stream viewer, but not a complete all-state checkpoint. See the reconnect limits below. |
| Exact emulator restore | `ghostty_snapshot_encode*` and `ghostty_snapshot_decoder_*`; one-shot or incremental restore, both screens/history, terminal metadata, optional Kitty image records, unfinished parser input. | Can support a new same-version checkpoint path. It is not directly consumable as ANSI bytes by the existing Ghostty surface. |
| State inspection | `ghostty_terminal_get`, grid/row/cell access, cursor and pending-wrap state, active screen, modes, colors, title, PWD, dimensions, scrollback counts, search and selection APIs. | Server-side terminal text/context extraction and structured inspection need not scrape the GUI. Shell-provided metadata is distinct from OS process metadata. |
| Custom rendering | `GhosttyRenderState` captures rows, cells, styles, cursor, colors and image placements, with dirty tracking, overscan and row identity. | Enables a renderer written by the embedder. It does not expose the complete Ghostty GPU renderer as a stable library. |
| Input | Mode-aware legacy/Kitty keyboard encoding; X10, UTF-8, SGR, URxvt and SGR-Pixels mouse encoding; focus and paste support. | Server-side input encoding is possible if the protocol carries events. Today's already-encoded client bytes do not automatically benefit. |
| Replies and effects | PTY reply callback, size/device/color-scheme queries, title/PWD changes, clipboard, bell, notifications, progress, OSC 133 semantic prompts, OSC 7501 program status, reset and render-hold callbacks. | The server can remain the sole query authority while detached and publish metadata to viewers. Each effect still needs an explicit owner and registration. |
| Graphics | Kitty image storage, decoded pixels, placements and animation APIs; image records in binary snapshots when enabled. | Headless state can retain graphics. Drawing and restoring images into the existing GUI are additional integration work. |

Sources: [terminal header][terminal], [formatter header][formatter], [snapshot header][snapshot-header], [snapshot guide][snapshots], [render header][render-header], [rendering guide][rendering], [input guide][input], [effects guide][effects], [images guide][images], [API conventions][conventions].

## Reconnect: ANSI replay and binary snapshots are different contracts

### Existing ANSI path

The official formatter documents recreating the screen “as closely as possible” with `GHOSTTY_FORMATTER_EXTRAS_ALL`. The factory formats the active screen only. The implementation explicitly says that formatting all screens requires separate screen formatting. It is not an all-screen serialization operation. It also emits modes before content and has no extra for title, dynamic cursor color, image payloads or parser continuation. [Formatter header][formatter], [formatter implementation][formatter-source].

Consequences:

- A reconnect while the alternate screen is active cannot be assumed to preserve the hidden primary screen for a later return to the shell.
- The presence of all extras does not prove correct replay under every restored mode, origin/margin combination or pending-wrap condition.
- Default trimming is enabled. VT with trimming disabled preserves trailing blank rows; the other formatter settings and destination initial state still matter.
- Title and dynamic cursor color require separate handling on the current ANSI path. Kitty image storage is not reconstructed by formatting text and styles.
- A snapshot taken between bytes of UTF-8, CSI, OSC or APC needs parser-boundary handling. The 1.0 continuation API can export the exact unfinished suffix when tracking was enabled before those bytes arrived. It is not automatically appended by the formatter. [Terminal continuation API][terminal].

Ibudo already addresses several of these problems through its replay patch and supplemental title/cursor sequences. There is no evidence here that the upstream 1.0 formatter replaces that complete contract. Upstream has its own pending-wrap and blank-row tests, but they were only inspected, not run against Ibudo's scenarios. [Local emulator][local-emu], [local replay patch][local-replay], [upstream formatter][formatter-source].

### Official binary snapshot path

The binary encoder captures terminal state rather than emitting escape sequences. Its ordered record stream places usable state and parser continuation before a `READY` marker, followed by older history and image pixels, ending at `FINISH`. `ghostty_snapshot_decoder_ready()` returns a usable terminal; `next()` restores history pages or image/frame pixels. The terminal can receive live output, render and resize between decoder calls. History arrives newest first. [Snapshot guide][snapshots], [snapshot header][snapshot-header].

This directly addresses reconnects with large scrollback, but it has constraints:

1. Enable `GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES` before input arrives. It defaults to zero. At a non-ground VT/UTF-8 boundary without retained continuation, encoding returns `GHOSTTY_INVALID_VALUE`. Reaching ground permits encoding without tracking.
2. Keep the terminal unchanged for the duration of encoding. Callbacks are synchronous. Ibudo still needs a consistent snapshot/output sequence boundary and transport framing; upstream explicitly says its codec is not a complete transport-ready replay system. [Codec overview][snapshot-codec].
3. A decoder creates a new `GhosttyTerminal`. No public API identified here installs that handle into Ibudo's existing internal `ghostty_surface_t`. Converting the restored terminal back to VT would inherit the formatter's omissions. A direct renderer/import bridge would be new work.
4. Decoder reads are synchronous; zero bytes means permanent EOF, not “try later.” Restore callbacks and caller-owned effects separately. The terminal handle does not restore a shell, PTY, socket or Go session.
5. Viewer state is not a portable terminal checkpoint. Focus belongs to the destination; selection, scrolled viewport, hover, dirty/search flags and similar presentation state reset. [Snapshot field classification][snapshot-fields].
6. History restores uncompressed by default. `GHOSTTY_SNAPSHOT_DECODER_OPT_COMPRESS_HISTORY` avoids inflating the entire saved history before recompressing it. Kitty image limits are supplied by the decoder, not inherited from the snapshot. Builds without Kitty graphics skip image records. [Snapshot guide][snapshots].
7. Pin and negotiate an exact compatible codec/library combination before using this as a durable or cross-version wire format. “Format 1” alone does not establish compatibility under the published policy.

## Input, replies and metadata ownership

Key and mouse encoders copy terminal modes when `*_set_from_terminal()` runs; they do not stay attached. Synchronize before encoding or after state changes. Mouse geometry/button state remain caller-owned. Keyboard synchronization resets the macOS Option-as-Alt setting, which must be reapplied if used. Focus encoding requires checking mode 1004. `ghostty_terminal_paste()` uses current modes and emits through the PTY callback, including bracketed paste and applicable Kitty clipboard events. [Input guide][input].

For the current Ibudo architecture, retain one answer to each application query: the server's. The tagged stream handler includes DECRQSS, XTGETTCAP and OSC color replies, which overlap with Ibudo's `0002-server-queries.patch`. Title reporting is an official option, off by default, overlapping with the intent of `0003-no-title-report.patch`. These are candidates for removing local patches after equivalence testing, not proof that those patches can be deleted now. [Upstream handler][stream-handler], [terminal options][terminal], [local query patch][local-queries], [local title patch][local-title].

Callbacks execute synchronously during VT processing. Do not recursively feed the same terminal, and copy borrowed strings/buffers before retaining them. Same-handle operations require external serialization. A blocking callback blocks terminal processing. Host queries require data from the host, such as pixel size and color scheme; merely registering `WRITE_PTY` does not invent that information. [Effects guide][effects], [API conventions][conventions].

The title/PWD callbacks and OSC 133 semantic prompt reports can supply server-owned terminal context. Program status and progress are application-reported signals. They are not authoritative PID, exit or filesystem records. Clipboard and desktop notifications need detached/multi-viewer behavior defined by Ibudo. The current viewer-side query filter remains relevant because the native presentation parser can otherwise answer a query again. [Terminal header][terminal], [local query filter][local-filter].

## Graphics and source discrepancies

The released graphics API supports Kitty images, placements, virtual placeholders, relative placements and animations. The documented default storage limit is 10 MB; zero disables storage/protocol handling. File, temporary-file and shared-memory transmission are off by default. Cell pixel size must be supplied for render placements. The embedder draws images and advances animation time. Render state copies placement data, not image pixels; access pixels under the terminal's lifetime/synchronization rules. [Images guide][images], [graphics header][graphics].

Two discrepancies should not be hidden:

- The announcement lists Wuffs image decoding among bundled dependencies, but the tagged images guide says the embedder supplies PNG decoding. The tagged `src/terminal/sys.zig` initializes `decode_png` to null for a library artifact, and `ghostty_sys_set(...DECODE_PNG...)` installs the callback. For this integration, the tagged implementation supports requiring an embedder-provided decoder; do not assume PNG support from the announcement. [Announcement][announcement], [system header][sys-header], [system implementation][sys-source].
- An older field-classification comment says snapshots omit Kitty images. The same release's snapshot guide, C header, codec implementation and C tests explicitly include images and placements. The executable codec and public snapshot contract are stronger evidence than that stale comment. Image support remains conditional on build features and limits, and was not tested here. [Field-classification comment][snapshot-fields], [snapshot codec implementation][snapshot-implementation], [C snapshot implementation and tests][snapshot-c], [snapshot guide][snapshots].

No support for every graphics protocol is claimed. The released images guide describes Kitty graphics. This does not establish Sixel or iTerm image support, nor image preservation through Ibudo's existing ANSI reconnect path.

## Current Ibudo fit and recommended next step

Current source inspection found two distinct dependencies:

- The Go server build pins headless Ghostty to `9f62873bf195e4d8a762d768a1405a5f2f7b1697`, applies three VT patches, and links it through cgo. `ghostty.go` owns the headless terminal, routes replies to the PTY and emits VT snapshots with supplemental metadata. [Server build script][local-build], [emulator][local-emu].
- The GhosttyKit patch documentation pins the full app embedding to Ghostty 1.3.1, `332b2aefc6e72d363aa93ab6ecfc86eeeeb5ed28`, with host-managed IO/configuration and renderer changes. That is independent of `vt-1.0.0`. [Embedding patch documentation][local-embedding].

The current cgo code uses `GhosttyTerminalOptions` and `GhosttyFormatterTerminalOptions` at construction. The 1.0 C constructors instead take columns/rows directly and configure formatter behavior through setters. Scrollback limits are explicit options. Therefore changing only the revision pin is insufficient. [Local emulator][local-emu], [terminal header][terminal], [formatter header][formatter].

Recommendation: plan one bounded server-only migration to the stable 1.0 C API, retaining the existing native renderer and ANSI reconnect contract initially. Compare the three patches against released behavior, and preserve required replay behavior until proven equivalent. Evaluate binary snapshots in a separate experiment with an explicit consumer path and version agreement. Do not redesign the native renderer merely to consume them.

Acceptance work for that future migration should cover detached query replies with no duplicate viewer replies; main/alternate screen transitions; trailing blank rows, wrapping, cursor and margins; reconnect inside UTF-8/escape sequences; shell metadata; resize; large history; and Kitty images if supported by Ibudo's product contract. This note proves source/API availability, not migration compatibility, performance, GUI fidelity or runtime correctness. The initial research did not implement or build the migration. Subsequent implementation evidence follows.

## Implementation update

The worktree now builds its headless server from `vt-1.0.0` commit `0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec`, using checksum-pinned Zig 0.17.0 and the released C API. Native GhosttyKit remains at 1.3.1 with Zig 0.15.2. The shallow source checkout reports runtime version `1.0.0-dev+0fa3d57`; its headers and Mach-O current version are 1.0.0. The source hash, patches and build scripts remain covered by the server fingerprint.

Implemented:

- Rebased the ANSI replay patch, retaining both-screen reconstruction, modes-after-cells ordering and cursor restoration. Blank-row handling now comes from upstream.
- Deleted the title-report patch. Replaced the former 219-line query patch with a small negative XTGETTCAP fallback. Upstream supplies DECRQSS, color, known capability, device attribute and version replies. The server configures TN from the launched shell's TERM.
- Added bounded parser-continuation tracking to ANSI reconnects. Split UTF-8, CSI, OSC, explicit-ID hyperlinks and alternate-screen transitions pass replay tests at every byte boundary. A continuation exceeding 1 MiB fails explicitly while unfinished and becomes snapshotable again after a replayable boundary. No-ID hyperlink runs can serialize as adjacent identical URI runs, so byte-for-byte serialization equality uses explicit IDs.
- Added attached read-only `context`, documented in `TerminalServer/PROTOCOL.md`. It copies visible text, title, PWD, active screen, cursor and OSC 133 prompt state under the existing terminal lock. These remain application-reported observations.
- Added `just terminal-server-vt1-probe`, a standalone public-API consumer. It validates incremental binary snapshots with live input before history completes, primary/alternate history, partial UTF-8/CSI/OSC, title/PWD, cursor and a raw RGB Kitty image. It also validates legacy/application/Kitty keyboard modes, disabled/enabled SGR mouse reporting and plain/bracketed paste. It is not linked into the server or app.

Verification on 2026-11-11:

- Baseline and migrated `just terminal-server-test` passed with `-race -count=1`; `just terminal-server-lint` passed.
- New query tests reproduce missing TN/unknown-key replies before the fallback, then pass after it. DA1, DA2, XTVERSION and known color-count capability responses are covered.
- The standalone probe passed with three binary snapshots, each restoring deferred history and image records after READY.
- All eight isolated startup/lifecycle checks passed both against the build helper and the helper embedded in `IbudoDebug.app`.
- `just build-debug-app` passed using shared DerivedData. The packaged helper passes `codesign --verify --deep --strict` and loads bundled `@rpath/libghostty-vt.1.dylib`.
- Both build freshness checks, shell syntax checks and `git diff --check` passed. No Swift source changed.
- Sol's read-only review found one P2 issue: upstream silently ignores unknown capability queries. The negative fallback and TERM configuration above resolve it; focused tests demonstrated failure before the fix and passing afterward. No other shipping blockers were reported. The small fix was verified locally, not by a second review.

Limits: no installed user app/server was replaced or restarted, and no GUI acceptance run was performed. Existing resize/prompt divergence, duplicate native graphics replies, and replay latency are not claimed fixed. Binary snapshots remain an experiment because their codec is unstable and the native surface has no import bridge. Structured input, progress/notification callbacks, durable terminal checkpoints, and remote/multi-machine clients are not wired into production by this migration.

## Sources

All GitHub source links below use release commit `0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec`.

[announcement]: https://mitchellh.com/writing/libghostty-1-0
[docs]: https://lib.ghostty.org/
[tag]: https://api.github.com/repos/ghostty-org/ghostty/git/tags/6b38d55f04e66ebecc472d8be19946edcc6d2e9d
[commit-api]: https://api.github.com/repos/ghostty-org/ghostty/commits/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec
[releases]: https://api.github.com/repos/ghostty-org/ghostty/releases?per_page=15
[version]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt/version.h
[vt-header]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt.h
[internal-header]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty.h#L1-L11
[packaging]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/PACKAGING-LIBGHOSTTY.md
[stability]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/stability.md
[features]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/features.md
[conventions]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/conventions.md
[zig-api]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/lib_vt.zig#L1-L9
[terminal]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt/terminal.h
[formatter]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt/formatter.h
[formatter-source]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/terminal/formatter.zig
[snapshots]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/guides/snapshots.md
[snapshot-header]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt/snapshot.h
[snapshot-codec]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/terminal/snapshot/main.zig
[snapshot-fields]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/terminal/snapshot/terminal.zig#L217-L243
[snapshot-implementation]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/terminal/snapshot/snapshot.zig
[snapshot-c]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/terminal/c/snapshot.zig
[render-header]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt/render.h
[rendering]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/guides/rendering.md
[input]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/guides/input.md
[effects]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/guides/effects.md
[stream-handler]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/terminal/stream_terminal.zig
[images]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/dist/doxygen/pages/guides/images.md
[graphics]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt/kitty_graphics.h
[sys-header]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/include/ghostty/vt/sys.h
[sys-source]: https://github.com/ghostty-org/ghostty/blob/0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec/src/terminal/sys.zig#L15-L21
[local-emu]: /Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/TerminalServer/ghostty.go
[local-build]: /Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/scripts/build-terminal-server.sh
[local-replay]: /Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/TerminalServer/Patches/ghostty-vt/0001-replay-formatter.patch
[local-queries]: /Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/TerminalServer/Patches/ghostty-vt/0002-server-queries.patch
[local-title]: /Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/TerminalServer/Patches/ghostty-vt/0003-no-title-report.patch
[local-filter]: /Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/IbudoTerminalRuntime/LocalServer/LocalServerQueryFilter.swift
[local-embedding]: /Users/asyl/.codex/worktrees/terminal-server-prototype/ibudo/vendor/libghostty-spm/Patches/ghostty/README.md
