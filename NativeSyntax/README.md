# Native syntax assets

This package owns native highlighting dependencies independently of the web Changes pane. It pins Shiki 4.3.1 and Rolldown 1.1.5. Runtime rendering uses JavaScriptCore and AppKit, with no browser, network, Node process, or installed CLI.

From the repository root:

```
just native-syntax-install
just native-syntax-build
just native-syntax-test
```

Commit the lockfile and generated `IbudoWebAssets/NativeSyntax` resources. App builds consume those resources without running a JavaScript package manager. SwiftPM copies the same directory into its resource bundle; Xcode copies it into the app.

The build includes Shiki core, Oniguruma WASM, Gruvbox Dark Hard, and all 235 language registrations. Canonical names, aliases, and grammar file extensions resolve through `languages.json`; each entry lists its transitive grammar dependencies. Registrations are deduplicated on disk and loaded on demand. Grammar definitions are shipped as data, not evaluated as JavaScript.

The Swift runtime uses one serial background queue and reuses its highlighter. It returns only UTF-16 ranges and foreground colors; fonts, wrapping, word-change backgrounds, and comment selection remain native. Sources larger than 256 KiB or containing a line above 10,000 UTF-16 units remain plain. Shiki's per-line tokenization limit is 500 ms (Shiki’s default); incomplete tokenization falls back to plain text, with one retry for a cold grammar whose scanner compilation consumed the budget. Output is capped at 50,000 tokens. These limits are safeguards, not a hard deadline: cancellation cannot interrupt JavaScriptCore while it executes a synchronous call.

`THIRD-PARTY-NOTICES.txt` includes the installed packages' distributed license files, including the Shiki grammar and theme packages, and Oniguruma's BSD notice. `ONIGURUMA-LICENSE.txt` is retained from https://github.com/kkos/oniguruma/blob/v6.9.10/COPYING.
