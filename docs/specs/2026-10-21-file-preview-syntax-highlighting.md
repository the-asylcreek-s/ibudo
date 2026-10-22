# File preview syntax highlighting

File previews reuse the native Git diff highlighter and Gruvbox colors for local
and managed SSH source files. Unsupported languages and sources outside the
existing tokenizer budgets remain readable as plain text.

## Ownership and flow

1. `LocalFilePreviewService` or `RemoteFilePreviewRuntime` loads source text.
2. `FilePreviewRuntimePaneStateAdapter` projects it into `FilePreviewTextContent`.
3. `FilePreviewRuntimePaneBridge` injects `NativeSyntaxHighlighter.shared` into
   `FilePreviewPaneView`, including its Markdown source fallback.
4. `FilePreviewTextHost` updates the existing selectable native text view.
5. `FilePreviewSyntaxController` tokenizes a source/path snapshot asynchronously.
   It cancels on replacement or teardown and rejects late completions.
6. `NativeSyntaxDrawing`, shared with Git diffs, applies foreground colors during
   drawing. It does not replace text, selection, layout, or comment attributes.

The app owns the engine dependency. `IbudoAppShell` continues to depend on the
injected closure rather than importing `IbudoDiffRuntime`.

Language lookup uses the lowercase extension, or the basename for extensionless
files such as `justfile` and `Dockerfile`. Token offsets use UTF-16, matching
TextKit. The existing engine limits are 256 KiB of source, 10,000 UTF-16 units per
line, and 50,000 output tokens. Truncated source prefixes use the same limits.

## Verification on 2026-10-21

- Live local `Package.swift` from `/Users/asyl/Documents/ibudo` displayed syntax
  colors. The same file through managed SSH profile `mini`, in the same remote
  directory, displayed the same colors. The remote extensionless `justfile` also
  displayed syntax colors. Wrap and refresh controls were exercised.
- 88 focused component tests passed, covering syntax lifecycle, Unicode offsets,
  selection, viewport, wrapping, comments, Git drawing, and remote loading. Coverage was disabled and execution was serial.
- Repository `swiftlint lint --no-cache --only-rule file_length` passed with
  warnings and no errors. `git diff --check` passed.
- Quality review found no blocking issues.

The normal component build is blocked on this main revision by existing
`@testable import Ibudo` statements in `SSHProfilesRuntimePublicationTests.swift`
and `SSHStartupTraceRecordingTests.swift`. The focused run excluded these two
files through `EXCLUDED_SOURCE_FILE_NAMES`; their source was not changed.

Remote manual refresh currently clears the ready content and recreates the text
host, resetting its viewport. This behavior predates highlighting. The new
controller preserves selection and viewport when syntax results arrive on a
surviving host. Fixing remote refresh requires separate lifecycle work.
