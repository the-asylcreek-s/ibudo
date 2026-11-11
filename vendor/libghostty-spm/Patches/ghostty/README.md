# Ghostty Patches

This directory is the single place for local upstream Ghostty patches used by
the `libghostty-spm` build pipeline.

## Rules

- Keep patches numbered so they apply in a stable order.
- Prefer standard unified diff files (`.patch`) when the upstream context is
  stable.
- Use executable patch scripts (`.sh`) only when upstream context is too
  unstable for a reliable diff.
- Every patch in this directory must be safe to re-run.
- Patches here are applied automatically by `Script/build-ghostty.sh`, so they
  affect macOS, iOS, and Mac Catalyst builds equally.

## Current goal

This patch workflow exists so we can carry host-managed IO work required for
sandboxed iOS, macOS, and Mac Catalyst integration without hiding upstream
modifications inside ad-hoc build script edits.

## Host configuration export

`0009-host-configuration.patch` adds
`ghostty_string_s ghostty_config_host_configuration(ghostty_config_t)`.
Call after `ghostty_config_finalize`; release the returned bytes with
`ghostty_string_free`. Allocation failure returns an empty string.

The JSON contains `command`, `environment`, `cursorColor`, `cursorText`, and
`scrollbackLimit`.
`command` is null, `{"kind":"shell","value":"..."}`, or
`{"kind":"direct","arguments":["..."]}`. Arguments come directly from
Ghostty's parsed command, including empty arguments from repeated literal
spaces. `environment` is the finalized configured environment map, not the
process environment. Each cursor field is null, `"#rrggbb"`,
`"cell-foreground"`, or `"cell-background"`. `scrollbackLimit` is Ghostty's
`scrollback-limit` in bytes.

Ibudo builds Ghostty 1.3.1 at `332b2aefc6e72d363aa93ab6ecfc86eeeeb5ed28` with
Zig 0.15.2 through `just ghosttykit-build` (`scripts/build-ghosttykit.sh`). The
script owns the disposable `.build/ghosttykit/ghostty` checkout and resets it
before a rebuild. `just ghosttykit-verify-fresh` fails when the artifact is
missing or older than these patches. It requires Xcode's Metal Toolchain; install that
component with `xcodebuild -downloadComponent MetalToolchain` if absent, then
run `xcrun --kill-cache` to clear any cached missing-tool result.

The generated arm64 framework lives at `BinaryTarget/GhosttyKit.xcframework`.
Its presence selects the local SwiftPM binary and enables
`GHOSTTY_HOST_CONFIGURATION` for GhosttyTerminal and its tests. Without that
artifact, the manifest retains the published remote binary, which lacks
0009 and 0010; the `IbudoServerLab` build fails in that case. Remove the local
framework to return to the remote binary.

The native build uses Zig's LLVM archiver to combine static libraries. Apple's
`libtool` on this SDK discards some Zig archive members with alignment warnings,
which otherwise leaves SIMD, gettext, and OS logging symbols unresolved.
The wrapper is scoped to this build's PATH and preserves the original inputs.
