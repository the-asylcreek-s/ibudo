# Stable SSH tool plugin installation

## Contract

Every managed SSH bootstrap deploys the app's canonical bundled `ibudo.nvim` and
`ibudo-tmux` plugins to `~/.ibudo/integrations/ibudo.nvim` and
`~/.ibudo/integrations/ibudo-tmux`. Both app channels use these stable remote paths
on Linux and macOS. Matching files are reused; changed files replace the managed
plugin trees, including removing stale files. No version names in configured paths.
Local release/debug installation remains unchanged. Do not edit user configuration
or restart tools. Existing tools pick up changes through their normal reload/start.

## Tasks and ownership

1. Go helper worker: add a bounded internal stdin installer under
   `RemoteHelpers/ibudo-remote/internal/toolintegration`, wire the helper CLI, and
   test first install, reuse, update, executable files, stale removal, malformed
   paths, symlink rejection, concurrent installation, and recovery. Keep installed
   copies recoverable across interrupted replacement. No new external dependency.
2. Swift worker: read the bundled canonical plugin trees; send them over the
   existing authenticated private SSH connection after helper verification, before
   transports start. Run for warm and cold connections. Installation failure is
   diagnosed without terminating the native SSH terminal. Add accurate tool status
   to startup details, and acknowledge reused shell integration. Tests cover actual
   payload/request and bootstrap wiring. Own Swift source and SwiftPM tests only.
3. Parent: documentation, project generation, helper bundles, build and live Linux
   and macOS verification, plus independent specification and correctness reviews.

## Wire contract

Command: `ibudo-remote internal-install-tool-integrations`.
Input JSON: `{"plugins":[{"name":"ibudo.nvim","files":[{"path":"lua/ibudo/init.lua","contents":"BASE64","executable":false}]},{"name":"ibudo-tmux","files":[...]}]}`.
Exactly the two named plugins, nonempty regular files lists, relative clean paths.
Bound input to 4 MiB, decoded contents to 2 MiB total, and 512 files total.
Output exactly `installed\n` if either tree changed, otherwise `unchanged\n`.
No arbitrary destinations. The Go helper validates input and destination ownership,
refuses symlinks/special files, stages privately, serializes installs with a bounded
lock, verifies and replaces managed trees, and recovers prior interrupted swaps.

## Verification

Focused Go and SwiftPM suites, full helper tests, bundle rebuild and freshness
check, generated Xcode project, IbudoDebug build with shared DerivedData, repository
SwiftLint file_length gate, git diff check. Live connect coder-adapt-backend with
missing plugin trees, compare installed contents to source, reconnect and verify
unchanged files plus startup details. Check portable installer on a Mac profile.
Do not modify unrelated files or tests.

## Verified result

- Go helper suite passed; installer race tests passed, including lock release after
  process death and interrupted-swap recovery. Replacement uses two renames with
  a recoverable backup, not an atomic directory exchange.
- 57 focused SwiftPM tests across six suites passed, including actual bundled
  helper install/reuse, payload bytes/modes, warm/cold ordering and status results.
- Helper artifacts rebuilt for Linux amd64/arm64 and Darwin arm64; freshness check
  passed. Xcode generation and IbudoDebug build passed using shared DerivedData.
- Repository file-length lint exited 0; diff whitespace check passed.
- IbudoDebug `coder-adapt-backend` first installation produced all 13 canonical
  plugin files with matching bytes and executable flags. Reconnect reported
  plugins up to date and preserved every file modification timestamp.
- IbudoDebug `mini` reused the existing macOS plugin files with matching contents
  and unchanged timestamps. Both hosts reached Ready with directory tracking.
- Startup details showed shell integration ready independently from installed or
  up-to-date tool plugins. Existing tool processes/configuration were not modified.
- With Ruby available and the Neovim loader configured, both remote tools
  registered in IbudoDebug. The command palette showed tmux sessions, windows,
  panes, and the Neovim buffer. The Neovim file-open action completed successfully.
- An ad-hoc-signed Debug build could not reach Coder. Rebuilding with the normal
  Apple Development signing identity restored connectivity; no source change or
  deletion of Local Network entries was needed.
